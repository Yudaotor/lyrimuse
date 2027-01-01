import AppKit
import Combine
import LyrimuseCore
import Foundation
import CoreGraphics

// 灵动岛:展开区 / 对齐接线 / 音浪包络 / 出场几何 / 稳态宽-展开宽不变量。
// 由 main.swift 的注册表按组调用;往这一组加断言就写进下面这个函数体里(顺序执行,失败只计
// 数不中断)。要开新的一组见 main.swift 顶部说明。

private typealias B = NotchWidthBounds
private typealias D = NotchWidthRangeDrag
private typealias DR = NotchTrackDropRules
private typealias EQ = NotchEarEqualizer
private typealias H = NotchHoverHit
private typealias L = NotchCardLayout
private typealias Loc = NotchLyricsLocation
private typealias M = NotchExpandedMetrics
private typealias MR = ListenMilestoneRules
private typealias Motion = NotchEarProgressMotion
private typealias N = NoLyricsAutoHide
private typealias O = NotchOutline
private typealias Q = NotchQuickAction
private typealias R = NotchLyricRowMetrics
private typealias RG = NotchTrackRevealGate
private typealias Rule = NotchCornerRule
private typealias V = NotchVisibility
private typealias X = NotchTopRowAcrossNotch

private typealias NotchEarStringPair = NotchEarPair<String>
private typealias NotchStringLyricsStorage = NotchLyricsStorage<String>
private typealias NotchStringHiddenMemory = NotchLyricsHiddenMemory<String>
private typealias NotchIntFlipPlanner = NotchArtworkFlipPlanner<Int>

private final class FeedSink {
    var line: String? { didSet { writes += 1 } }
    var writes = 0
}

@MainActor
func runNotchTests() {
    // ---- 灵动岛展开区高度:按里面真正会渲染的东西算 ----
    //
    // 现象是「没有歌词的时候这块太大、很多空的地方」:展开区原来恒高 76 且 alignment .top,
    // 而三样内容里两样是条件渲染的(没歌词就没有预览行、没时长就没有进度条),两样都缺时
    // 里面只剩一排三键,剩下 41pt 全是底部空白。
    //
    // 这一组断言守两件事:①三样齐时**跟改动前逐字相等**(76),不是顺手改了既有布局;
    // ②每一段的增量正好是当初推出 76 时用的那几个数,不能被随手调松。
    do {
        expectEqual(M.height(hasLyricPreview: true, hasScrubber: true), 76,
                    "岛展开区: 有歌词有时长 = 76(必须跟改动前逐字相等)")
        expectEqual(M.height(hasLyricPreview: true, hasScrubber: true),
                    M.maxHeight(),
                    "岛展开区: 三样齐就等于窗口/预览容器用的那个 Max(默认参数)")
        expectEqual(M.height(hasLyricPreview: false, hasScrubber: true), 59,
                    "岛展开区: 没歌词省掉预览行的 17pt")
        expectEqual(M.height(hasLyricPreview: true, hasScrubber: false), 52,
                    "岛展开区: 没时长省掉进度条那 24pt")
        expectEqual(M.height(hasLyricPreview: false, hasScrubber: false), 35,
                    "岛展开区: 两样都没有只剩三键+底边距(用户截图里那个状态)")
        // 恒有的那一段必须够放下三键(22)+底边距(10),不然最下面那排会被 alignment .top 裁掉
        expectEqual(M.height(hasLyricPreview: false, hasScrubber: false) >= 32, true,
                    "岛展开区: 最小高度仍装得下三键+底边距,不会裁按钮")
        // 单调:多一样内容不能反而变矮
        expectEqual(M.height(hasLyricPreview: true, hasScrubber: false)
                    > M.height(hasLyricPreview: false, hasScrubber: false), true,
                    "岛展开区: 加一段内容必须变高")
    }

    // ---- 展开区「曲目信息头部」+「下一句预览」用户开关 ----
    //
    // 两个新维度跟上面 hasLyricPreview/hasScrubber 那两个曲目级数据信号性质不同:是用户
    // 设置,设置一变会触发 NotchLyricsWindowController 重算几何(见该文件的六条订阅),
    // 所以 maxHeight 不必再像 hasScrubber 那样按"最坏情况"钉死——这组断言守的正是这条
    // 不对称:hasLyricPreviewPossible 能让 maxHeight 真的变小,trackInfoHeight 能让它真的变大。
    do {

        // trackInfoHeight 本身:0 = 四个开关全关,不占地方( 封面并回歌词行过
        // 一轮、后来又被要求重新加回头部自己一枚——现在**参与**这个函数的算术,固定贴文字块
        // 左边,不是"并排/堆叠"两选一那种复杂度,见 trackInfoHeight 的提醒)
        expectEqual(M.trackInfoHeight(showsArtwork: false, showsTitle: false, showsArtist: false, showsAlbum: false), 0,
                    "曲目信息头部: 四个开关全关 = 0")
        expectEqual(M.trackInfoHeight(showsArtwork: false, showsTitle: true, showsArtist: false, showsAlbum: false),
                    M.trackInfoTitleLineHeight,
                    "曲目信息头部: 只开歌名 = 歌名行高本身,没有多余间距")
        expectEqual(M.trackInfoHeight(showsArtwork: true, showsTitle: false, showsArtist: false, showsAlbum: false),
                    M.trackInfoArtworkSide,
                    "曲目信息头部: 只开封面 = 封面边长本身")
        // 三行文字都开:三档行高之和 + 两条行间距
        let threeLines = M.trackInfoTitleLineHeight + M.trackInfoArtistLineHeight + M.trackInfoAlbumLineHeight
            + 2 * M.trackInfoLineSpacing
        expectEqual(M.trackInfoHeight(showsArtwork: false, showsTitle: true, showsArtist: true, showsAlbum: true),
                    threeLines, "曲目信息头部: 三行文字 = 三档行高之和 + 两条行间距")
        // 单调:多开一行不能反而变矮
        expectEqual(M.trackInfoHeight(showsArtwork: false, showsTitle: true, showsArtist: true, showsAlbum: false)
                    > M.trackInfoHeight(showsArtwork: false, showsTitle: true, showsArtist: false, showsAlbum: false),
                    true, "曲目信息头部: 多开一行文字必须变高")
        // 封面固定贴文字块左边,取 max 不取和:封面(32)比三行文字矮时,加封面不改变总高度;
        // 封面比文字高时,总高度等于封面高度,不是"封面+文字"叠加。
        expectEqual(M.trackInfoHeight(showsArtwork: true, showsTitle: true, showsArtist: true, showsAlbum: true),
                    max(M.trackInfoArtworkSide, threeLines),
                    "曲目信息头部: 封面+三行文字 = 两者较大值(并排,不是堆叠)")
        expectEqual(M.trackInfoHeight(showsArtwork: true, showsTitle: false, showsArtist: false, showsAlbum: false)
                    <= M.trackInfoHeight(showsArtwork: true, showsTitle: true, showsArtist: true, showsAlbum: true),
                    true, "曲目信息头部: 加文字不能让总高度比只有封面时矮")

        // 快捷操作:头部右侧那排按钮是并排的第三块,同样取 max 不取和。
        // 不传 = false,老调用点算出来的高度一个数都不变(上面那几条断言就是没传的)。
        expectEqual(M.trackInfoHeight(showsArtwork: false, showsTitle: false, showsArtist: false, showsAlbum: false,
                                      showsActions: true),
                    M.trackInfoActionsHeight, "曲目信息头部: 四项全关只开快捷操作 = 按钮行高本身(22)")
        expectEqual(M.trackInfoHeight(showsArtwork: false, showsTitle: true, showsArtist: true, showsAlbum: true,
                                      showsActions: true),
                    threeLines, "曲目信息头部: 三行文字比按钮行高,开快捷操作不改高度")
        expectEqual(M.trackInfoHeight(showsArtwork: false, showsTitle: false, showsArtist: false, showsAlbum: true,
                                      showsActions: true),
                    max(M.trackInfoAlbumLineHeight, M.trackInfoActionsHeight),
                    "曲目信息头部: 只开一行矮文字时由按钮行撑高(max,不是叠加)")
        expectEqual(M.trackInfoActionsHeight, 22, "曲目信息头部: 按钮行高跟展开区播放控制三键的命中尺寸同档")

        // height(...) 把 trackInfoHeight 原样加一整块(含它自己的间距),0 = 完全不影响原有契约
        expectEqual(M.height(hasLyricPreview: true, hasScrubber: true, trackInfoHeight: 0), 76,
                    "展开区高度: trackInfoHeight 传 0 必须跟原有契约逐字相等")
        // 两份间距(现象是"标题首行贴到上面边"):一份贴头部上边(离
        // topRow 的间距)、一份贴下边(离歌词行的间距),不是原来的一份。
        expectEqual(M.height(hasLyricPreview: true, hasScrubber: true, trackInfoHeight: threeLines),
                    76 + threeLines + M.trackInfoTopSpacing + M.trackInfoSpacing,
                    "展开区高度: 有头部时整块 + 上下各一份间距一次性加上")
        expectEqual(M.trackInfoSpacing >= 2 * M.lyricListLineSpacing, true,
                    "曲目信息头部: 离歌词的间距不能小于歌词行距的两倍,不然专辑名看着像歌词的第一行")

        // maxHeight 的两个新维度各自独立生效,且跟对应的 height(...) 严丝合缝(真正的不变量:
        // 窗口按 max 开、内容按当前设置算,给定同一组设置,两者必须相等,否则要么裁按钮要么白留空)
        expectEqual(M.maxHeight(hasLyricPreviewPossible: true, trackInfoHeight: 0), 76,
                    "岛展开区: 默认设置下 maxHeight 仍是 76")
        expectEqual(M.maxHeight(hasLyricPreviewPossible: false, trackInfoHeight: 0),
                    M.height(hasLyricPreview: false, hasScrubber: true, trackInfoHeight: 0),
                    "岛展开区: 关掉「下一句预览」开关后,maxHeight 必须真的变矮,且等于此时的 height(...)")
        expectEqual(M.maxHeight(hasLyricPreviewPossible: false, trackInfoHeight: 0), 59,
                    "岛展开区: 关掉「下一句预览」省下 17pt,跟没歌词时是同一个数(同一块内容)")
        expectEqual(M.maxHeight(hasLyricPreviewPossible: true, trackInfoHeight: threeLines),
                    M.height(hasLyricPreview: true, hasScrubber: true, trackInfoHeight: threeLines),
                    "岛展开区: 开着「下一句预览」+ 曲目信息头部拉满时,maxHeight 必须等于此时的 height(...)")
        // 单调性延伸到新维度:多一块内容(头部)不能反而让 max 变矮
        expectEqual(M.maxHeight(trackInfoHeight: threeLines) > M.maxHeight(trackInfoHeight: 0), true,
                    "岛展开区: 开曲目信息头部必须让 maxHeight 变高,不能纹丝不动")
    }

    // ---- 展开区「播放控制键」用户开关 ----
    //
    // 跟上面 hasLyricPreviewPossible 同一个性质:纯用户设置,不是曲目级数据信号,maxHeight
    // 不必按"最坏情况"钉死,关掉之后窗口真的能变矮。这组断言守:①默认(不传 hasControls)
    // 必须逐字维持改动前的既有契约,不能因为加了这个参数悄悄改变默认行为;②关掉之后正好
    // 省下 controlsBlock 这一整块,不多不少;③maxHeight 的新维度跟 height(...) 严丝合缝。
    do {
        // 默认参数(不传 hasControls)必须跟改动前逐字相等——这两条是上面第一组断言已经
        // 覆盖过的数字,这里重复断言是为了明确"加新参数没有偷偷改默认值"这件事本身。
        expectEqual(M.height(hasLyricPreview: true, hasScrubber: true), 76,
                    "播放控制键: 不传 hasControls 时必须维持改动前的默认值 76")
        expectEqual(M.height(hasLyricPreview: false, hasScrubber: false), 35,
                    "播放控制键: 不传 hasControls 时两样都没有仍是 35(默认开)")
        // 关掉播放控制键:整块(含它的 10pt 底边距)不占地方
        expectEqual(M.height(hasLyricPreview: false, hasScrubber: false, hasControls: false), 0,
                    "播放控制键: 三样(预览/进度条/控制键)都关 = 0,不留任何空白")
        expectEqual(M.height(hasLyricPreview: true, hasScrubber: true, hasControls: false),
                    76 - M.controlsBlock,
                    "播放控制键: 关掉之后正好省下 controlsBlock 这一整块,不多不少")
        // 单调:关掉控制键不能反而变高
        expectEqual(M.height(hasLyricPreview: true, hasScrubber: true, hasControls: false)
                    < M.height(hasLyricPreview: true, hasScrubber: true, hasControls: true), true,
                    "播放控制键: 关掉之后总高度必须变矮")
        // maxHeight 的新维度:能让窗口真的变矮,且跟对应的 height(...) 严丝合缝
        expectEqual(M.maxHeight(hasControlsPossible: false),
                    M.height(hasLyricPreview: true, hasScrubber: true, hasControls: false),
                    "播放控制键: 关掉后 maxHeight 必须真的变矮,且等于此时的 height(...)")
        expectEqual(M.maxHeight(hasControlsPossible: false) < M.maxHeight(hasControlsPossible: true), true,
                    "播放控制键: maxHeight 关掉控制键必须比开着时矮")
    }

    // ---- 没有曲目时的空闲面板(05 章决策 #31、05 章决策 127)----
    //
    // 三档:两行字 49、上次那首(封面 32)54、再加一句歌词 62;右边那排键用了两行(或在编辑)时按 46 留,68。
    // 编辑台舞台按「顶行 + 歌词行上限 + maxHeight」留,
    // 最省配置(下一句预览关、控制键关、头部全关 → maxHeight 只剩进度条 24pt)下最高那档也得放得进;真窗口的高度里单独有一项兜着它。
    do {
        expectEqual(M.idlePanelHeight(showsLastTrack: false, showsQuote: false), 49, "空闲面板: 两行字那一档")
        expectEqual(M.idlePanelHeight(showsLastTrack: false, showsQuote: true), 49, "空闲面板: 没有上次那首时不留歌词那一行")
        expectEqual(M.idlePanelHeight(showsLastTrack: true, showsQuote: false), 54, "空闲面板: 上次那首按封面高度留")
        expectEqual(M.idlePanelHeight(showsLastTrack: true, showsQuote: true), 62, "空闲面板: 再加一句歌词,行高同歌手那一行")
        expectEqual(M.idlePanelHeight(showsLastTrack: true, showsQuote: true, actionRows: 2), 68, "空闲面板: 两行键比三行字高,按两行键留")
        expectEqual(M.idlePanelHeight(showsLastTrack: false, showsQuote: false, actionRows: 2), 68, "空闲面板: 没有上次那首时两行键同样按 46 留")
        expectEqual(M.idlePanelMaxHeight, 68, "空闲面板: 最高那一档按两行键算")
        expectEqual(M.quickActionMaxRows, NotchQuickSlots.rowCount, "空闲面板: 最高那档的行数跟格子行数一致")
        let shape = NotchIdlePanelShape(showsLastTrack: true, showsQuote: true, promptShowing: false)
        expectEqual([shape.height(actionRows: 1), shape.height(actionRows: 2)], [62, 68], "空闲面板: 形状并上键的行数定高度")
        let prompt = NotchIdlePanelShape(showsLastTrack: true, showsQuote: true, promptShowing: true)
        expectEqual([prompt.showsLastTrack, prompt.showsQuote, prompt.height(actionRows: 2) == 49], [false, false, true],
                    "空闲面板: 挂着新播放器提议时按两行字那档,不画上次那首、不按格子行数留")
        let stageFloor = NotchLyricRowMetrics.rowHeight
            + M.maxHeight(hasLyricPreviewPossible: false, hasControlsPossible: false, trackInfoHeight: 0)
        expectEqual(M.idlePanelMaxHeight <= stageFloor, true,
                    "空闲面板: 最高 \(M.idlePanelMaxHeight) 必须放得进最省配置下的编辑台舞台(歌词行上限 + maxHeight = \(stageFloor))")
        let controller = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI/NotchLyricsWindowController.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(controller, "geo.notchHeight + NotchExpandedMetrics.idlePanelMaxHeight"), true,
                    "空闲面板(契约): 真窗口高度单独留一项最高那档,歌词行调到最矮时面板也不被裁")
        func ui(_ name: String) -> String {
            (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("lyrimuse/UI/" + name), encoding: .utf8)) ?? ""
        }
        let view = ui("NotchLyricsView.swift"), topRow = ui("NotchLyricsView+TopRow.swift"), preview = ui("NotchPreviewChrome.swift")
        expectEqual(sourceHas(view, "height: controller.idlePanelHeight, alignment: .top)"), true,
                    "空闲面板(契约): 面板的框跟卡片高度读同一个 idlePanelHeight")
        expectEqual(sourceHas(controller, "NotchIdleLastTrack.panelShape(track: track, quote: quote, promptShowing: offer != nil)")
                    && sourceHas(preview, "NotchIdleLastTrack.panelShape(track: track, quote: quote, promptShowing: false)"), true,
                    "空闲面板(契约): 真窗口和编辑台预览按同一份「上次那首」定高度,真窗口另看新播放器提议")
        let chrome = ui("NotchChromeSource.swift")
        expectEqual(sourceHas(sourceBody("var idlePanelHeight: CGFloat {", in: chrome),
                              "idlePanelShape.height(actionRows: NotchQuickEdit.shownRowCount(idleQuickSlots, visibleSlots: idleQuickVisibleSlots,\nediting: quickEditing && !hasTrack),\nhintHeight: hasTrack ? 0 : quickEditHintHeight)"), true,
                    "空闲面板(契约): 高度并上那排键用了几行,在空闲卡片上编辑时按两行、加按钮行下面那句说明")
        expectEqual(sourceHas(controller, "if hoverOpening, !hasTrack { NotchIdleLastTrack.shared.rerollQuote() }"), true,
                    "空闲面板(契约): 每次悬停展开换一句")
        expectEqual(sourceHas(topRow, "let equalizerOnLeft = !isIdleNoTrack &&")
                    && sourceHas(topRow, "let equalizerOnRight = !isIdleNoTrack && (collapsed ||"), true,
                    "空闲面板(契约): 没有曲目时两只耳朵都不画音浪")
        // 右边那排跟展开卡头部同一份格子、同一套排法和就地编辑入口(05 章决策 204)。
        let expandedSource = ui("NotchLyricsView+Expanded.swift")
        let idleRow = sourceBody("private var idleQuickActions: some View", in: expandedSource)
        expectEqual([sourceHas(sourceBody("var idleExpandedPanel: some View", in: expandedSource), "idleQuickActions"),
                     sourceHas(idleRow, "let slots = controller.idleQuickSlots"),
                     sourceHas(idleRow, "let visibleSlots = controller.idleQuickVisibleSlots"),
                     sourceHas(idleRow, "NotchQuickEditGrid(controller: controller, slots: slots, visibleSlots: visibleSlots"),
                     sourceHas(idleRow, "quickActionRows(slots: slots, visibleSlots: visibleSlots, favorited: nil, idle: true,"),
                     sourceHas(idleRow, ".background(NotchQuickEditMarker(kind: .row).padding(-6))"),
                     sourceHas(idleRow, "let lead = controller.idleQuickLead")],
                    [true, true, true, true, true, true, true],
                    "空闲面板(契约): 那排读同一份格子、平时和编辑时各走头部那排同一份画法,垫着同一个编辑标记")
        expectEqual(sourceHas(idleRow, "available: { NotchQuickIdle.role($0) != .same || quickActionAvailable($0, favorited: nil) })")
                    && sourceHas(idleRow, "available: { NotchQuickIdle.role($0) != .dimmed && quickActionAvailable($0, favorited: nil) }"), true,
                    "空闲面板(契约): 调灰的键平时照画(不当空格),编辑时按画不出调淡")
        let idleCell = sourceBody("private func idleQuickActionCell(_ action: NotchQuickAction) -> some View", in: expandedSource)
        expectEqual([sourceHas(idleCell, "case .same:\nquickActionCell(action, favorited: false)"),
                     sourceHas(idleCell, "case .resume:\nidleResumeButton"),
                     sourceHas(idleCell, "withheldReason: \"\\(action.displayName) · \\(L10n.t(\"未在播放\"))\") {}")],
                    [true, true, true], "空闲面板(契约): 三种画法:同放歌时、继续播放、调灰点了不动")
        let resume = sourceBody("private var idleResumeButton: some View", in: expandedSource)
        expectEqual(sourceHas(resume, "IdlePlaybackActions.resume(player: player)") && sourceHas(resume, "IdlePlaybackActions.openPlayerApp(player)"),
                    true, "空闲面板(契约): 继续播放走停播页同一套动作")
        let rows = sourceBody("private func quickActionRows(", in: expandedSource)
        expectEqual(sourceHas(rows, "if let cell = visible.action, idle {\nidleQuickActionCell(cell)"), true,
                    "空闲面板(契约): 空闲卡片那排每格按 idleQuickActionCell 画")
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let runner = (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/Settings/LyrimuseActionRunner.swift"),
                                  encoding: .utf8)) ?? ""
        let router = (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/Settings/DeepLinkRouter.swift"),
                                  encoding: .utf8)) ?? ""
        expectEqual(sourceHas(runner, "case .toggleMenuBarPanelHotkey:\nMenuBarStatusItem.shared.togglePanelFromDeepLink()")
                    && sourceHas(router, "MenuBarStatusItem.shared.togglePanelFromDeepLink(quick:"), true,
                    "菜单栏面板落点(契约): 快捷键和深链 menubar-panel 照旧挂在菜单栏图标下面")
        // 灵动岛上点开的面板:挂在那颗键正下方、卡片下沿下面,开在这扇灵动岛那块屏,开着时卡片撑着展开(05 章决策 167)。
        let toggleBody = sourceBody("func toggleMenuBarPanel(from button: NSView?)", in: controller)
        expectEqual(sourceHas(toggleBody, "let open = MenuBarStatusItem.shared.togglePanel(below: { [weak self] in self?.menuBarPanelAnchor(button: buttonRect) },\n"
                              + "onClose: { [weak self] in self?.setMenuBarPanelHold(false) })\nsetMenuBarPanelHold(open)")
                    && !toggleBody.contains("togglePanelFromDeepLink"), true,
                    "菜单栏面板落点(契约): 灵动岛上的键不走挂菜单栏图标那条,面板收起时放开展开卡")
        let anchorBody = sourceBody("private func menuBarPanelAnchor(button: NSRect?)", in: controller)
        expectEqual(sourceHas(anchorBody, "guard let card = cardScreenFrame, let screen = window?.screen ?? NSScreen.main else { return nil }")
                    && sourceHas(anchorBody, "let rect = MenuBarPanelPlacement.notchAnchor(button: key, cardBottom: card.minY)")
                    && sourceHas(anchorBody, "return (rect, screen.visibleFrame)"), true,
                    "菜单栏面板落点(契约): 锚点是那颗键 + 卡片此刻的下沿,可用区取灵动岛那块屏")
        expectEqual(sourceHas(controller, "let next = expandedByUser || alertHold || milestoneHold || peekHold || menuBarPanelHold\n"), true,
                    "菜单栏面板落点(契约): 面板开着时卡片撑着展开,不跟面板叠、再点同一颗收得起来")
        expectEqual(sourceHas(sourceBody("private func followCardBottom()", in: controller),
                              "guard menuBarPanelHold, lastMenuBarPanelAnchor?.minY != card.minY else { return }\n"
                              + "MenuBarStatusItem.shared.repositionPanel()")
                    && sourceHas(controller, "objectWillChange.receive(on: DispatchQueue.main)\n"
                                 + ".sink { [weak self] _ in MainActor.assumeIsolated { self?.followCardBottom() } }\n"
                                 + ".store(in: &subscriptions)"), true,
                    "菜单栏面板落点(契约): 卡片下沿变了面板跟着重摆")
        let buttons = ui("NotchButtons.swift")
        expectEqual(sourceHas(sourceBody("private final class PassThroughView: NSView", in: buttons),
                              "override func hitTest(_ point: NSPoint) -> NSView? { nil }"), true,
                    "菜单栏面板落点(契约): 垫在键底下的测量视图不接点击和悬停")
        expectEqual(sourceHas(preview, "func toggleMenuBarPanel(from button: NSView?) {}"), true,
                    "菜单栏面板落点(契约): 编辑台预览里点不开真面板")
    }

    // MARK: - VocalEnvelope:灵动岛音浪的人声包络(起音脉冲 + 换气泄放)
    //
    // 钉住形状,不钉具体常数值(四个常数是按手感调的起点):字内稳态 1、起音那一拍 1+onsetBoost、
    // 按 attackMs 指数衰回、字间从 1 按 releaseMs 指数泄到 gapFloor、行首之前按地板、没有逐字 1。
    do {
        func w(_ text: String, _ start: Int, _ dur: Int) -> SyncedLyricWord {
            SyncedLyricWord(text: text, startMs: start, durationMs: dur)
        }
        let words = [w("a", 1000, 400), w("b", 1400, 400), w("c", 2400, 300)]
        let amp: (Int) -> Double = { VocalEnvelope.amplitude(atMs: $0, words: words) }
        let boost = VocalEnvelope.onsetBoost
        let floor = VocalEnvelope.gapFloor

        expectEqual(VocalEnvelope.amplitude(atMs: 1200, words: []), VocalEnvelope.idleAmplitude, "人声包络: 没有逐字 → idle 幅度")
        expectEqual(amp(1000), 1 + boost, "人声包络: 字起音那一刻 = 1 + onsetBoost")
        let tau = Int(VocalEnvelope.attackMs)
        expectEqual(abs(amp(1000 + tau) - (1 + boost * exp(-1))) < 1e-9, true, "人声包络: 一个 attack 时间常数后衰到 1 + boost/e")
        expectEqual(amp(1000 + 3 * tau) < 1.02, true, "人声包络: 三个时间常数后基本回到稳态 1")
        expectEqual(amp(1000 + 3 * tau) >= 1, true, "人声包络: 字内永不低于稳态 1")
        expectEqual(amp(1400), 1 + boost, "人声包络: 紧接的下一个字起音重新给满脉冲")
        // 字间空档:从 1 泄放,单调递减,趋向地板,不低于地板
        let g0 = amp(1800), g1 = amp(1900), g2 = amp(2100), g3 = amp(2399)
        expectEqual(abs(g0 - 1) < 1e-9, true, "人声包络: 上一字刚结束那一刻仍是 1(泄放从 1 开始)")
        expectEqual(g0 > g1 && g1 > g2 && g2 > g3, true, "人声包络: 空档里单调泄放")
        expectEqual(g3 > floor && g3 < floor + 0.05, true, "人声包络: 泄放趋向地板 gapFloor(599ms ≈ 2.4τ 时已在地板上方 0.05 内),不穿透")
        let rt = Int(VocalEnvelope.releaseMs)
        expectEqual(abs(amp(1800 + rt) - (floor + (1 - floor) * exp(-1))) < 1e-9, true, "人声包络: 一个 release 时间常数后 = floor + (1-floor)/e")
        expectEqual(amp(500), floor, "人声包络: 行首第一个字之前没有上一字终点,按地板")
        expectEqual(amp(2900) < 1 && amp(2900) > floor, true, "人声包络: 最后一个字之后 200ms 同样在泄放中")
        expectEqual(VocalEnvelope.releaseMs <= 300, true, "人声包络: 泄放时间常数 ≤300ms,上一行尾巴不能盖住下一行第一个字的起音")
        expectEqual(VocalEnvelope.attackMs < VocalEnvelope.releaseMs, true, "人声包络: 上升快于回落")
    }

    // ---- EqualizerBarCurve:音浪柱高曲线(每根条子各走各的、平滑、不塌底) ----
    do {
        let count = 5
        let t0 = 800_000_000.0
        let times = (0..<3000).map { t0 + Double($0) / 30.0 }

        // 速度按条序铺开 —— "一条条单独在动"靠的就是这个,收成一样快就只剩相位差
        let rates = (0..<count).map { EqualizerBarCurve.rate(bar: $0, barCount: count) }
        expectEqual(rates.first!, EqualizerBarCurve.rateSlowest, "音浪速度: 第一根走最慢那档")
        expectEqual(rates.last!, EqualizerBarCurve.rateFastest, "音浪速度: 最后一根走最快那档")
        expectEqual(zip(rates, rates.dropFirst()).allSatisfy { $0 < $1 }, true, "音浪速度: 按条序单调变快")
        expectEqual(EqualizerBarCurve.rate(bar: 0, barCount: 1), 1, "音浪速度: 只有一根时不做铺开,避免除零")
        expectEqual(EqualizerBarCurve.rate(bar: 99, barCount: count), EqualizerBarCurve.rateFastest,
                    "音浪速度: 条序越界夹到最快那档")

        // 黄金角递推:任意根数都不会有两根落到同一个相位上(等分相位则会"依次推过去")
        let wrapped = (0..<count).map { EqualizerBarCurve.phase(bar: $0).truncatingRemainder(dividingBy: 2 * .pi) }
        let closest = (0..<count).flatMap { i in ((i + 1)..<count).map { abs(wrapped[i] - wrapped[$0]) } }.min() ?? 0
        expectEqual(closest > 0.5, true, "音浪相位: 五根条子的相位两两拉得开,没有两根同步")

        // 形状值与纯函数性
        let shapes = times.flatMap { t in (0..<count).map { EqualizerBarCurve.shape(bar: $0, barCount: count, time: t) } }
        expectEqual(shapes.allSatisfy { $0 >= 0 && $0 <= 1 }, true, "音浪形状: 形状值恒在 0…1")
        expectEqual(shapes.max()! > 0.95 && shapes.min()! < 0.05, true, "音浪形状: 真的走得满,不是缩在中间一小段")
        expectEqual(EqualizerBarCurve.shape(bar: 2, barCount: count, time: t0),
                    EqualizerBarCurve.shape(bar: 2, barCount: count, time: t0),
                    "音浪形状: 同一时刻永远同一个值(纯函数,重算 body 不会无故抽动)")

        // 振幅口径:只压缩能跳多高,乘完再夹
        expectEqual(EqualizerBarCurve.level(bar: 0, barCount: count, time: t0, amplitude: 0), 0,
                    "音浪柱高: 振幅 0 → 只剩地板")
        let levels = times.flatMap { t in (0..<count).map { EqualizerBarCurve.level(bar: $0, barCount: count, time: t, amplitude: 1) } }
        expectEqual(levels.allSatisfy { $0 >= 0 && $0 <= 1 }, true, "音浪柱高: 比例恒在 0…1")
        expectEqual(times.contains { t in (0..<count).contains { EqualizerBarCurve.level(bar: $0, barCount: count, time: t, amplitude: 1.25) >= 1 } }, true,
                    "音浪柱高: 起音脉冲 1.25 乘完再夹,顶得到上限")
        expectEqual(EqualizerBarCurve.level(bar: 2, barCount: count, time: t0, amplitude: 0.6)
                        < EqualizerBarCurve.level(bar: 2, barCount: count, time: t0, amplitude: 1), true,
                    "音浪柱高: 换气地板 0.6 把柱高按比例压低")

        // 下面四条是这套曲线的身份,改坏任何一条观感都会退回被否掉的形态
        var spreads: [Double] = []
        var jumps: [Double] = []
        var perBar = Array(repeating: [Double](), count: count)
        var previous: [Double]? = nil
        for t in times {
            let row = (0..<count).map { EqualizerBarCurve.level(bar: $0, barCount: count, time: t, amplitude: 1) }
            spreads.append(row.max()! - row.min()!)
            if let p = previous {
                jumps.append(zip(row, p).map { abs($0 - $1) }.reduce(0, +) / Double(count))
                for b in 0..<count { perBar[b].append(abs(row[b] - p[b])) }
            }
            previous = row
        }
        let meanJump = jumps.reduce(0, +) / Double(jumps.count)
        let meanSpread = spreads.reduce(0, +) / Double(spreads.count)
        let barSpeeds = perBar.map { $0.reduce(0, +) / Double($0.count) }

        expectEqual(levels.min()! >= EqualizerBarCurve.floorLevel - 1e-9, true,
                    "音浪身份: 地板托着 —— 低谷的条子仍是一根短棍,不会缩成一个点(去掉地板会有 16.6% 的时间贴在满量程 12% 以下)")
        expectEqual(meanJump < 0.055, true,
                    "音浪身份: 逐帧位移有上限 —— 换成「快速冲顶 + 指数泄放」的非对称脉冲会到 0.082,那是一直在抽搐")
        expectEqual(meanJump > 0.025, true,
                    "音浪身份: 逐帧位移有下限 —— 再慢下去就是黏稠地漂,看不出在动")
        expectEqual(barSpeeds.max()! / barSpeeds.min()! > 2, true,
                    "音浪身份: 最快那根比最慢那根快一倍以上 —— 各走各的,不是整排一个节奏")
        expectEqual(meanSpread > 0.35, true,
                    "音浪身份: 柱间落差够大 —— 加一条全组共享的驱动会把它压到 0.31,那时五根同起同落")

        // 预排关键帧(交给 Core Animation 播的那一段)必须逐点等于按时刻现算的值 ——
        // 换成关键帧只是换了「谁来按帧推」,曲线本身一个点都不能变。
        let step = 1.0 / 30
        let amp: (Double) -> Double = { t in t - t0 < 1 ? 1.25 : 0.6 }
        let frames = EqualizerBarCurve.keyframes(barCount: count, start: t0, step: step, count: 61, amplitude: amp)
        expectEqual(frames.count, count, "音浪关键帧: 每根条子一条序列")
        expectEqual(frames.allSatisfy { $0.count == 61 }, true, "音浪关键帧: 每条序列点数 = count")
        let exact = (0..<count).allSatisfy { b in
            (0..<61).allSatisfy { i in
                let t = t0 + Double(i) * step
                return frames[b][i] == EqualizerBarCurve.level(bar: b, barCount: count, time: t, amplitude: amp(t))
            }
        }
        expectEqual(exact, true, "音浪关键帧: 逐点等于 level(time:amplitude:) 现算的值,振幅按每个采样时刻各求一次")
        expectEqual(EqualizerBarCurve.keyframes(barCount: count, start: t0, step: 0, count: 10, amplitude: amp).isEmpty, true,
                    "音浪关键帧: 步长非正时不排(防死循环 / 除零)")
    }

    // ---- NotchReveal:出场「从刘海撑开」的起始几何与时序 ----
    do {
        expectEqual(NotchReveal.startWidthFraction(notchWidth: 180, cardWidth: 360), 0.5,
                    "出场: 从真刘海两侧撑开,起始宽 = 刘海 / 卡宽")
        expectEqual(NotchReveal.startWidthFraction(notchWidth: 0, cardWidth: 360), 0.12,
                    "出场: 无刘海屏给 12% 细缝,不能凭空出现")
        expectEqual(NotchReveal.startWidthFraction(notchWidth: 400, cardWidth: 360), 0.9,
                    "出场: 刘海比卡宽还宽时夹到 0.9,仍留撑开量")
        expectEqual(NotchReveal.startWidthFraction(notchWidth: 180, cardWidth: 0), 1,
                    "出场: 卡宽 0 不做除法,直接终态")
        expectEqual(abs(NotchReveal.startHeightFraction(topRowHeight: 32, cardHeight: 76) - 32.0 / 76.0) < 1e-9, true,
                    "出场: 起始高只露顶行")
        expectEqual(NotchReveal.startHeightFraction(topRowHeight: 32, cardHeight: 32), 0.9,
                    "出场: 只有顶行(收起态)时夹到 0.9,仍有一点纵向动作")
        expectEqual(NotchReveal.startHeightFraction(topRowHeight: 32, cardHeight: 0), 1,
                    "出场: 卡高 0 直接终态")
        expectEqual(NotchReveal.heightDelay < NotchReveal.contentDelay, true,
                    "出场: 先开始往下长,再淡入内容")
        expectEqual(abs(NotchReveal.totalDuration - 0.30) < 1e-9, true,
                    "出场: 总时长 0.30s(最晚一条轨)")
        expectEqual(NotchReveal.totalDuration < 0.4, true,
                    "出场: 比退场 0.2s 长但不拖沓")
    }

    // ---- 「收起时显示歌词」三档与顶行歌词的几何(NotchLyricsPlacement / NotchTopRowLyrics,05 章决策 158)----
    do {
        expectEqual([NotchLyricsPlacement(showsLyrics: true, inTopRow: false), NotchLyricsPlacement(showsLyrics: false, inTopRow: false),
                     NotchLyricsPlacement(showsLyrics: true, inTopRow: true), NotchLyricsPlacement(showsLyrics: false, inTopRow: true)],
                    [.belowRow, .hidden, .topRow, .hidden],
                    "歌词三档: 旧配置开 = 歌词行、关 = 不显示;关着时不看放在哪")
        expectEqual(NotchLyricsPlacement.allCases.map { NotchLyricsPlacement(showsLyrics: $0.storage.showsLyrics, inTopRow: $0.storage.inTopRow ?? true) }, NotchLyricsPlacement.allCases,
                    "歌词三档: 存回两个设置再读出来不变")
        expectEqual(NotchLyricsPlacement.hidden.storage.inTopRow == nil, true, "歌词三档: 选不显示不改放在哪,再打开回到原处")
        expectEqual([NotchLyricsPlacement.topRow.presentation(currentLineInEar: false), NotchLyricsPlacement.belowRow.presentation(currentLineInEar: false),
                     NotchLyricsPlacement.hidden.presentation(currentLineInEar: false)],
                    [.topRow, .belowRow, .hidden], "歌词三档: 选「中间」照画顶行,有没有刘海都一样(有刘海时跨过刘海)")
        // 耳朵歌词(05 章决策 159):有一只耳朵放着当前句时,下面的歌词行和顶行都不再画当前句。
        expectEqual([NotchLyricsPlacement.belowRow.presentation(currentLineInEar: true), NotchLyricsPlacement.topRow.presentation(currentLineInEar: true),
                     NotchLyricsPlacement.hidden.presentation(currentLineInEar: true)],
                    [.hidden, .hidden, .hidden],
                    "耳朵歌词: 耳朵里放着当前句时歌词行、顶行一律按不显示画,不重复画当前句")
        // 「歌词放在」四档(NotchLyricsLocation,05 章决策 172):由三档和左右耳合成,有耳朵画当前句就是「耳朵」。
        expectEqual([Loc(placement: .belowRow, left: nil, right: nil), Loc(placement: .topRow, left: nil, right: nil),
                     Loc(placement: .hidden, left: nil, right: nil), Loc(placement: .hidden, left: .alternating, right: .alternating),
                     Loc(placement: .belowRow, left: .current, right: nil), Loc(placement: .topRow, left: nil, right: .alternating),
                     Loc(placement: .belowRow, left: .next, right: nil), Loc(placement: .belowRow, left: .next, right: .next),
                     Loc(placement: .hidden, left: .next, right: .current)],
                    [.lyricRow, .topRow, .hidden, .ears, .ears, .ears, .lyricRow, .lyricRow, .ears],
                    "歌词放在: 有耳朵画当前句(歌词 / 当前句)就是耳朵,只放下一句不算、照三档")
        expectEqual(Loc.allCases.map { $0.placement }, [.belowRow, nil, .topRow, .hidden],
                    "歌词放在: 选耳朵不改三档,别的档写回对应那一档")
        // 耳朵模块用字符串代替 App 的 NotchEarModule:lyrics / currentLine / nextLine 是歌词模块,其余不是。
        func lyric(_ m: String) -> NotchEarLyricModule? {
            switch m { case "lyrics": return .alternating; case "currentLine": return .current; case "nextLine": return .next; default: return nil }
        }
        let fallback = NotchEarStringPair(left: "artwork", right: "none")
        func go(_ to: Loc, _ l: String, _ r: String, remembered: NotchEarStringPair?) -> NotchLyricsEarSwitch<String> {
            to.earSwitch(current: NotchEarStringPair(left: l, right: r), remembered: remembered, lyrics: "lyrics", fallback: fallback, lyric: lyric)
        }
        expectEqual(go(.ears, "title", "artist", remembered: nil),
                    NotchLyricsEarSwitch(ears: NotchEarStringPair(left: "lyrics", right: "lyrics"), remembered: NotchEarStringPair(left: "title", right: "artist")),
                    "歌词放在: 选耳朵时两耳都设成歌词,记住原来的模块")
        expectEqual(go(.ears, "nextLine", "title", remembered: nil).remembered, NotchEarStringPair(left: "nextLine", right: "title"),
                    "歌词放在: 只放下一句时还不是耳朵档,选耳朵照样换成两耳歌词并记住")
        expectEqual(go(.ears, "currentLine", "nextLine", remembered: NotchEarStringPair(left: "title", right: "none")),
                    NotchLyricsEarSwitch(ears: NotchEarStringPair(left: "currentLine", right: "nextLine"), remembered: NotchEarStringPair(left: "title", right: "none")),
                    "歌词放在: 已经是耳朵档(自己配的组合)时再选耳朵不动")
        expectEqual([go(.lyricRow, "lyrics", "lyrics", remembered: NotchEarStringPair(left: "title", right: "artist")),
                     go(.hidden, "lyrics", "lyrics", remembered: NotchEarStringPair(left: "title", right: "artist")),
                     go(.topRow, "lyrics", "lyrics", remembered: NotchEarStringPair(left: "title", right: "artist"))].map(\.ears),
                    Array(repeating: NotchEarStringPair(left: "title", right: "artist"), count: 3),
                    "歌词放在: 从耳朵切回别的档,两耳回到切换前的模块")
        expectEqual(go(.lyricRow, "lyrics", "lyrics", remembered: NotchEarStringPair(left: "title", right: "artist")).remembered == nil, true,
                    "歌词放在: 用过的记忆清掉")
        expectEqual([go(.lyricRow, "lyrics", "lyrics", remembered: nil).ears,
                     go(.lyricRow, "currentLine", "title", remembered: nil).ears,
                     go(.lyricRow, "lyrics", "nextLine", remembered: NotchEarStringPair(left: "currentLine", right: "player")).ears,
                     go(.lyricRow, "player", "lyrics", remembered: NotchEarStringPair(left: "title", right: "lyrics")).ears],
                    [NotchEarStringPair(left: "artwork", right: "none"), NotchEarStringPair(left: "artwork", right: "title"),
                     NotchEarStringPair(left: "artwork", right: "nextLine"), NotchEarStringPair(left: "player", right: "none")],
                    "歌词放在: 只换画当前句的那只耳朵;没记住或记住的也画当前句时换成默认模块,下一句和别的模块不动")
        expectEqual([go(.topRow, "title", "nextLine", remembered: NotchEarStringPair(left: "album", right: "none")),
                     go(.hidden, "artwork", "none", remembered: nil)],
                    [NotchLyricsEarSwitch(ears: NotchEarStringPair(left: "title", right: "nextLine"), remembered: NotchEarStringPair(left: "album", right: "none")),
                     NotchLyricsEarSwitch(ears: NotchEarStringPair(left: "artwork", right: "none"), remembered: nil)],
                    "歌词放在: 别的档之间切时耳朵和记忆都不动")
        func edited(_ before: NotchEarStringPair, _ after: NotchEarStringPair, _ remembered: NotchEarStringPair?) -> NotchEarStringPair? {
            Loc.rememberedAfterEarEdit(before: before, after: after, remembered: remembered, lyric: lyric)
        }
        expectEqual([edited(NotchEarStringPair(left: "title", right: "artist"), NotchEarStringPair(left: "currentLine", right: "artist"), nil),
                     edited(NotchEarStringPair(left: "lyrics", right: "lyrics"), NotchEarStringPair(left: "title", right: "lyrics"), NotchEarStringPair(left: "album", right: "none")),
                     edited(NotchEarStringPair(left: "currentLine", right: "artist"), NotchEarStringPair(left: "title", right: "artist"), NotchEarStringPair(left: "album", right: "none")),
                     edited(NotchEarStringPair(left: "title", right: "artist"), NotchEarStringPair(left: "nextLine", right: "artist"), NotchEarStringPair(left: "album", right: "none"))],
                    [NotchEarStringPair(left: "title", right: "artist"), NotchEarStringPair(left: "album", right: "none"), nil, NotchEarStringPair(left: "album", right: "none")],
                    "歌词放在: 在耳朵浮层里改出耳朵档时记住改之前的两耳,改出耳朵档时清掉,不进不出时不动")
        // 快捷操作「显示 / 隐藏歌词」(NotchLyricsLocation.toggledHidden,05 章决策 173):记住那一档切到不显示,再按回到那一档。
        func press(_ s: NotchStringLyricsStorage) -> NotchStringLyricsStorage { Loc.toggledHidden(s, lyrics: "lyrics", fallback: fallback, lyric: lyric) }
        func store(_ placement: NotchLyricsPlacement, _ l: String, _ r: String, remembered: NotchEarStringPair? = nil, hidden: NotchStringHiddenMemory? = nil) -> NotchStringLyricsStorage {
            NotchStringLyricsStorage(placement: placement, ears: NotchEarStringPair(left: l, right: r), earsBeforeEarLyrics: remembered, beforeHidden: hidden)
        }
        let rowStore = store(.belowRow, "artwork", "none")
        expectEqual([press(rowStore), press(press(rowStore))],
                    [store(.hidden, "artwork", "none", hidden: NotchStringHiddenMemory(placement: .belowRow, ears: nil)), rowStore],
                    "隐藏歌词: 歌词行档按一下记住歌词行、切到不显示,两耳不动;再按回到歌词行、记忆清掉")
        let topStore = store(.topRow, "title", "nextLine")
        expectEqual([press(topStore), press(press(topStore))],
                    [store(.hidden, "title", "nextLine", hidden: NotchStringHiddenMemory(placement: .topRow, ears: nil)), topStore],
                    "隐藏歌词: 顶行档(耳朵只放下一句不算耳朵档)往返回到顶行,两耳不动")
        let earStore = store(.belowRow, "lyrics", "lyrics", remembered: NotchEarStringPair(left: "title", right: "artist"))
        expectEqual([press(earStore), press(press(earStore))],
                    [store(.hidden, "title", "artist", hidden: NotchStringHiddenMemory(placement: .belowRow, ears: NotchEarStringPair(left: "lyrics", right: "lyrics"))),
                     earStore],
                    "隐藏歌词: 耳朵档按一下两耳换回进耳朵前的模块、切到不显示;再按两耳都回到歌词、三档和进耳朵前的记忆都跟按之前一样")
        let mixedEars = store(.topRow, "currentLine", "nextLine")
        expectEqual(press(mixedEars),
                    store(.hidden, "artwork", "nextLine", hidden: NotchStringHiddenMemory(placement: .topRow, ears: NotchEarStringPair(left: "currentLine", right: "nextLine"))),
                    "隐藏歌词: 自己配的耳朵组合(没有进耳朵前的记忆)藏起时画当前句的那只换默认,下一句那只不动,记住三档和两耳")
        expectEqual(press(press(mixedEars)), store(.topRow, "currentLine", "nextLine", remembered: NotchEarStringPair(left: "artwork", right: "nextLine")),
                    "隐藏歌词: 再按两耳和三档原样回来,藏着时的两耳记成进耳朵前的模块")
        expectEqual([press(store(.hidden, "artwork", "none")), press(store(.hidden, "title", "none", hidden: NotchStringHiddenMemory(placement: .hidden, ears: nil)))],
                    [store(.belowRow, "artwork", "none"), store(.belowRow, "title", "none")],
                    "隐藏歌词: 不显示又没有记忆(在设置里选的)时按一下回到歌词行")
        expectEqual(press(store(.hidden, "album", "player", hidden: NotchStringHiddenMemory(placement: .belowRow, ears: nil))),
                    store(.belowRow, "album", "player"),
                    "隐藏歌词: 藏着时在耳朵浮层改了别的模块,回到歌词行时两耳照改过的样子")
        expectEqual([Loc.keepsHiddenMemory(from: .hidden, to: .hidden), Loc.keepsHiddenMemory(from: .hidden, to: .lyricRow),
                     Loc.keepsHiddenMemory(from: .hidden, to: .ears), Loc.keepsHiddenMemory(from: .lyricRow, to: .hidden)],
                    [true, false, false, false],
                    "隐藏歌词: 藏着时在设置里选了别的档就清掉记忆,再选一次不显示留着")

        expectEqual(NotchTopRowLyrics.fit(steadyWidth: 322, earWidth: 28, cardPadding: 10, notchWidth: 0),
                    NotchTopRowLyrics.Fit(cardWidth: 322, lyricWidth: 246), "顶行歌词: 按稳态宽,中间 = 宽 − 两耳 − 两侧内边距")
        expectEqual(NotchTopRowLyrics.fit(steadyWidth: 800, earWidth: 28, cardPadding: 10, notchWidth: 0),
                    NotchTopRowLyrics.Fit(cardWidth: 800, lyricWidth: 724), "顶行歌词: 设定再宽也按设定画,不按菜单栏两侧占用收窄")
        expectEqual(NotchTopRowLyrics.fit(steadyWidth: 100, earWidth: 28, cardPadding: 10, notchWidth: 0),
                    NotchTopRowLyrics.Fit(cardWidth: 136, lyricWidth: 60), "顶行歌词: 稳态宽太窄时抬到放得下最窄的一段歌词")
        // 有刘海的屏(05 章决策 174):歌词段扣掉刘海,刘海左右各一半;太窄时抬到放得下刘海加最窄一段。
        expectEqual([NotchTopRowLyrics.fit(steadyWidth: 406, earWidth: 28, cardPadding: 10, notchWidth: 185),
                     NotchTopRowLyrics.fit(steadyWidth: 200, earWidth: 28, cardPadding: 10, notchWidth: 185)],
                    [NotchTopRowLyrics.Fit(cardWidth: 406, lyricWidth: 145), NotchTopRowLyrics.Fit(cardWidth: 321, lyricWidth: 60)],
                    "跨刘海: 刘海屏上歌词段 = 宽 − 两耳 − 两侧内边距 − 刘海,太窄时抬到放得下刘海和最窄一段")
        expectEqual([NotchTopRowAcrossNotch.segments(lyricWidth: 145).left, NotchTopRowAcrossNotch.segments(lyricWidth: 145).right],
                    [72.5, 72.5], "跨刘海: 刘海左右两段等宽,卡片以刘海为中心")
        // 耳朵里的模块跟歌词段之间的空(05 章决策 176):封面 22 / 音浪 16 + 间距 5,两耳取较宽的 22 再加 10;刘海屏稳态 496 时歌词段 233。
        expectEqual([NotchTopRowLyrics.earLyricGap, NotchTopRowLyrics.earWidth(leftContent: 22, rightContent: 21),
                     NotchTopRowLyrics.fit(steadyWidth: 496, earWidth: NotchTopRowLyrics.earWidth(leftContent: 22, rightContent: 21), cardPadding: 10, notchWidth: 179).lyricWidth],
                    [10, 32, 233], "中间档耳朵: 封面左、音浪右时耳宽 32、歌词段 233,封面跟歌词空 10")
        // 扫表:封面、音浪、播放控制、时长、播放器图标、播放次数、文字模块各种组合(左右互换也算),两侧的空都不小于 10,
        // 较宽那只正好 10;耳宽 + 歌词段 + 内边距 + 刘海正好铺满卡片;稳态宽太窄时下限把空一起算进去。
        let earContents: [CGFloat] = [0, 16, 21, 22, 26, 37, 43, 47, 48, 60, 64, 85]
        var earGapMisses: [String] = []
        for l in earContents {
            for r in earContents {
                let ear = NotchTopRowLyrics.earWidth(leftContent: l, rightContent: r)
                for notch: CGFloat in [0, 179] {
                    let fit = NotchTopRowLyrics.fit(steadyWidth: 496, earWidth: ear, cardPadding: 10, notchWidth: notch)
                    let narrow = NotchTopRowLyrics.fit(steadyWidth: 100, earWidth: ear, cardPadding: 10, notchWidth: notch)
                    if min(ear - l, ear - r) != NotchTopRowLyrics.earLyricGap || 2 * ear + fit.lyricWidth + 20 + notch != fit.cardWidth
                        || narrow.cardWidth != 2 * (max(l, r) + 10) + 20 + notch + NotchTopRowLyrics.minimumLyricWidth {
                        earGapMisses.append("\(l)/\(r)/\(notch)")
                    }
                }
            }
        }
        expectEqual(earGapMisses, [], "中间档耳朵(扫表): 模块跟歌词段至少空 10,较宽那只正好 10,几何铺满卡片,下限算上这段空")
        // 跨刘海那一句的字缝与摆位(NotchTopRowAcrossNotch,05 章决策 174)。
        let cjkMeasure: (String) -> CGFloat = { CGFloat($0.count) * 13 }
        let latinMeasure: (String) -> CGFloat = { CGFloat($0.count) * 7 }
        let cjk5 = X.boundaries(words: ["我们在一起"], measure: cjkMeasure)
        expectEqual([cjk5.map(\.x), cjk5.map { $0.isWordBreak ? 1 : 0 }, cjk5.map { $0.insideWord ? 1 : 0 }],
                    [[0, 13, 26, 39, 52, 65], [1, 1, 1, 1, 1, 1], [0, 0, 0, 0, 0, 0]],
                    "跨刘海: 中文每个字之间都是词缝,句首句尾也算,没有一处在西文词里")
        expectEqual(X.boundaries(words: ["ab cd"], measure: latinMeasure).map(\.insideWord),
                    [false, true, false, false, true, false], "跨刘海: 西文词中间的缝标成在词里,挨着空格和句首句尾的不算")
        expectEqual(X.boundaries(words: ["ab cd"], measure: latinMeasure).map(\.isWordBreak),
                    [true, false, true, true, false, true], "跨刘海: 西文只有挨着空格的缝是词缝,词中间是字缝")
        expectEqual(X.boundaries(words: ["你", "好 ", "ok"], measure: latinMeasure).map(\.x), [0, 7, 14, 21, 28, 35],
                    "跨刘海: 逐字时间轴的词首尾相接、段内逐字量,同图层行的排法")
        // 放得下、居中、跨过刘海边:整句挪到刘海边正好落在字缝上,挪得不过一个字,句子不出带。
        func landsOnGap(_ f: X.LineFrame, origin: CGFloat, split: CGFloat, gaps: [X.Boundary]) -> Bool {
            guard let b = f.breakX else { return false }
            return abs(origin + f.x + b - split) < 0.001 && gaps.contains { $0.x == b }
        }
        let cjk9 = X.boundaries(words: ["我们在一起像老朋友"], measure: cjkMeasure)
        let centered = X.lineFrame(bandWidth: 145, split: 72.5, textWidth: 117, boundaries: cjk9,
                                   alignment: .center, rightToLeft: false, shiftLimit: 13)
        expectEqual([landsOnGap(centered, origin: 14, split: 72.5, gaps: cjk9), abs(centered.x) <= 6.5, centered.width == 145],
                    [true, true, true], "跨刘海(不劈字): 居中放得下的句子挪到刘海边落在字缝上,挪得不过半个字、只在带内挪")
        let cjk11 = X.boundaries(words: ["我们在一起像老朋友一样"], measure: cjkMeasure)
        expectEqual(X.lineFrame(bandWidth: 145, split: 72.5, textWidth: 143, boundaries: cjk11,
                                alignment: .center, rightToLeft: false, shiftLimit: 13),
                    X.LineFrame(x: 7.5, width: 130, breakX: 65, leftEnd: 72.5),
                    "跨刘海(不劈字): 放得下但带里余量不够挪时按放不下处理,停住时刘海边照样落在字缝上")
        // 西文(05 章决策 175):碰到刘海边的词整个挪到右段,左段末尾空一截;句首不动。
        let rock = X.boundaries(words: ["Rock the night away"], measure: latinMeasure)
        func rockFrame(_ side: LyricDuet.Side) -> X.LineFrame {
            X.lineFrame(bandWidth: 241, split: 120.5, textWidth: 133, boundaries: rock, alignment: side,
                        rightToLeft: false, shiftLimit: 13)
        }
        expectEqual(rockFrame(.leading), X.LineFrame(x: 0, width: 241, breakX: 105, leftEnd: 105),
                    "跨刘海(整词): 靠左时句首不动,跨刘海边的 away 整个挪到右段,左段末尾空出 15.5")
        expectEqual(rockFrame(.center), X.LineFrame(x: -3.5, width: 241, breakX: 63, leftEnd: 113.5),
                    "跨刘海(整词): 居中时 night away 挪到右段,句子连同那截空整体居中(外侧两头各空 50.5)")
        expectEqual(rockFrame(.trailing), X.LineFrame(x: -22.5, width: 241, breakX: 35, leftEnd: 120.5),
                    "跨刘海(整词): 靠右时放得进右段的最长一串整词放右段,其余贴着刘海放左段")
        let longWord = X.boundaries(words: ["supercalifragilistic"], measure: latinMeasure)
        expectEqual(X.lineFrame(bandWidth: 145, split: 72.5, textWidth: 140, boundaries: longWord, alignment: .leading,
                                rightToLeft: false, shiftLimit: 13),
                    X.LineFrame(x: 2.5, width: 145, breakX: 70, leftEnd: 72.5),
                    "跨刘海(整词): 词比右段还宽时才在字母间断,照字缝规则")
        let six = X.boundaries(words: ["one two three four five six"], measure: latinMeasure)
        let sixFrame = X.lineFrame(bandWidth: 145, split: 72.5, textWidth: 189, boundaries: six, alignment: .leading,
                                   rightToLeft: false, shiftLimit: 13)
        expectEqual(sixFrame, X.LineFrame(x: 0, width: 112, breakX: 56, leftEnd: 56),
                    "跨刘海(整词): 放不下时开头 three 整个在右段,滚到句尾时右段从 five 起、five six 整词都在右段")
        // 西文扫表:几句、几种宽度、三种对齐,静止时(放得下的那一帧、放不下的开头和句尾两帧)刘海边不落在西文词中间,两段都装得下。
        func clean(_ pos: CGFloat, _ gaps: [X.Boundary]) -> Bool {
            if let b = gaps.first(where: { abs($0.x - pos) < 0.001 }) { return !b.insideWord }
            guard let below = gaps.last(where: { $0.x < pos }) else { return false }
            return below.after == .space
        }
        var wordFails: [String] = []
        let sentences = ["Rock with you all night", "Girl close your eyes", "Let that rhythm get into you",
                         "Don't stop till you get enough", "I want to rock with you", "and when the groove is dead and gone"]
        for text in sentences {
            let gaps = X.boundaries(words: [text], measure: latinMeasure)
            let w = CGFloat(text.count) * 7
            for band in stride(from: CGFloat(120), through: 260, by: 10) {
                let split = band / 2
                for side in [LyricDuet.Side.leading, .center, .trailing] {
                    let f = X.lineFrame(bandWidth: band, split: split, textWidth: w, boundaries: gaps, alignment: side,
                                        rightToLeft: false, shiftLimit: 13)
                    let ok: Bool
                    if f.width >= w {
                        let natural: CGFloat = side == .leading ? 0 : side == .center ? (band - w) / 2 : band - w
                        let start = natural + f.x
                        let crosses = start < f.leftEnd - 0.001 && start + w > f.leftEnd + 0.001
                        ok = start >= -0.001 && start + w <= f.leftEnd + (band - split) + 0.001 && f.leftEnd <= split + 0.001
                            && (!crosses || clean(f.leftEnd - start, gaps))
                    } else {
                        let endStart = f.x + f.width - w
                        ok = f.x == 0 && clean(f.leftEnd, gaps) && clean(f.leftEnd - endStart, gaps)
                            && w - (f.leftEnd - endStart) <= band - split + 0.001
                    }
                    if !ok { wordFails.append("\(text.prefix(8))/\(Int(band))/\(side.rawValue)") }
                }
            }
        }
        expectEqual(wordFails, [], "跨刘海(整词): 6 句 × 15 种带宽 × 三种对齐,静止的每一帧西文词都不被刘海劈开、两段都装得下")
        let leading = X.lineFrame(bandWidth: 145, split: 72.5, textWidth: 26, boundaries: cjk11,
                                  alignment: .leading, rightToLeft: false, shiftLimit: 13)
        let rtl = X.lineFrame(bandWidth: 145, split: 72.5, textWidth: 143, boundaries: cjk11,
                              alignment: .center, rightToLeft: true, shiftLimit: 13)
        expectEqual([leading, rtl], [X.LineFrame(x: 0, width: 145, breakX: nil, leftEnd: 72.5),
                                     X.LineFrame(x: 0, width: 145, breakX: nil, leftEnd: 72.5)],
                    "跨刘海: 靠左放得下、没碰到刘海边的短句不挪(整句在左段);从右往左的句子不挪")
        // 放不下:开头停住、滚到句尾停住两个时刻刘海边都落在字缝上,行视图两头各让出不到一个字。
        let cjk16 = X.boundaries(words: [String(repeating: "字", count: 16)], measure: cjkMeasure)
        let long = X.lineFrame(bandWidth: 145, split: 72.5, textWidth: 208, boundaries: cjk16,
                               alignment: .center, rightToLeft: false, shiftLimit: 13)
        let endOrigin = long.x + long.width - 208
        expectEqual([long, X.LineFrame(x: 7.5, width: 130, breakX: 65, leftEnd: 72.5)].map { [$0.x, $0.width, $0.breakX ?? -1, $0.leftEnd] }
                    + [[cjk16.contains { abs(endOrigin + $0.x - 72.5) < 0.001 } ? 1 : 0]],
                    [[7.5, 130, 65, 72.5], [7.5, 130, 65, 72.5], [1]],
                    "跨刘海(不劈字): 放不下时开头停住和滚到句尾两个时刻刘海边都落在字缝上")
        var sweepFails: [String] = []
        for count in 1...16 {
            let gaps = X.boundaries(words: [String(repeating: "字", count: count)], measure: cjkMeasure)
            for side in [LyricDuet.Side.leading, .center, .trailing] {
                let w = CGFloat(count) * 13
                let f = X.lineFrame(bandWidth: 145, split: 72.5, textWidth: w, boundaries: gaps,
                                    alignment: side, rightToLeft: false, shiftLimit: 13)
                let ok: Bool
                if f.width >= w {
                    let origin: CGFloat = side == .leading ? 0 : side == .center ? (145 - w) / 2 : 145 - w
                    let crosses = origin < 72.5 && origin + w > 72.5
                    let inside = origin + f.x >= -0.001 && origin + f.x + w <= 145.001 && f.width == 145
                    ok = inside && (!crosses || landsOnGap(f, origin: origin, split: 72.5, gaps: gaps))
                } else {
                    let endOrigin = f.x + f.width - w
                    ok = landsOnGap(f, origin: 0, split: 72.5, gaps: gaps)
                        && gaps.contains { abs(endOrigin + $0.x - 72.5) < 0.001 } && f.x <= 13 && 145 - f.x - f.width <= 13
                }
                if !ok { sweepFails.append("\(count)字\(side.rawValue)") }
            }
        }
        expectEqual(sweepFails, [], "跨刘海(不劈字): 1～16 个字、三种对齐,静止时跨过刘海边的都落在字缝上、句子不出带;滚动的两头停住时也落在字缝上")
        expectEqual(NotchTopRowLyrics.minimumLyricWidth, MenuBarCenterLayout.minimumSpan, "顶行歌词: 最窄一段跟菜单栏正中歌词同一个数")

        let earLayout = NotchCardLayout(
            metrics: .init(cardPadding: 10, contentInset: 16, collapsedEarWidth: 34, milestonePanelHeight: 76,
                           trackDropHeight: 26, progressLineStrip: 4),
            isCollapsed: false, isExpanded: false, notchWidth: 179, contentTopInset: 32,
            steadyCardWidth: 362, expandedCardWidth: 706,
            lyricRowHeight: 44, expandedLyricListHeight: 0, hasTrack: true, isAdBreak: false, hasMilestone: false,
            hasTrackDrop: false, transientBannerActive: false, showsProgressLine: false, progressLineStyle: .bottom,
            showsLyrics: false, trackHasLyricPreview: true, trackHasScrubber: true, expandedShowsNextLine: true,
            expandedShowsControls: true, trackInfoShowsArtwork: false, trackInfoShowsTitle: false,
            trackInfoShowsArtist: false, trackInfoShowsAlbum: false, expandedShowsQuickActions: false)
        expectEqual([earLayout.cardWidth, earLayout.earWidth(cardWidth: earLayout.cardWidth), earLayout.cardHeight], [362, 81.5, 32],
                    "耳朵歌词: 稳态卡片按设定 362 画、两耳各 81.5,歌词行不画时卡片就是刘海那么高")
        var center = earLayout
        center.centeredControls = true
        expectEqual(center.showsCenteredControls, false, "居中控制: 物理刘海留空")
        center.notchWidth = 0
        expectEqual(center.topRowGap, 136, "居中控制: 四个 28pt 按钮和三个 8pt 间隙")
        center.showsLyrics = true
        center.contentTopInset = 44
        let originalHeight = center.cardHeight
        expectEqual(center.centeredLyricLift, 7, "居中控制: 歌词整体上移 7pt，靠下边缘多留一点空白")
        center.centeredControls = false
        expectEqual(center.centeredLyricLift, 0, "其他布局保持歌词位置")
        expectEqual(center.cardHeight, originalHeight, "居中控制: 上移不改变卡片高度")
        center.centeredControls = true
        center.contentTopInset = 36
        expectEqual(center.centeredLyricLift, 4, "居中控制: 紧凑高度下避开 28pt 按键热区")
        center.isExpanded = true
        expectEqual(center.centeredLyricLift, 0, "居中控制: 展开后给曲目信息留出空间")
        expectEqual(center.topRowGap, 136, "居中控制: 悬停展开时按钮位置不跳动")
        center.trackInfoShowsTitle = true
        let separateHeight = center.cardHeight
        center.inlineHeader = true
        expectEqual(center.expandedTrackInfoHeaderHeight, 0, "合并顶行不重复保留曲目信息行")
        expectEqual(center.cardHeight < separateHeight, true, "合并顶行只收回第二行高度")
        center.isExpanded = false
        expectEqual(center.cardHeight, 36 + center.lyricRowHeight, "常态高度与合并开关无关")
        center.hasTrack = false
        expectEqual(center.showsCenteredControls, false, "居中控制: 无曲目不显示按钮")
        func earLyrics(_ change: (inout NotchCardLayout) -> Void) -> Bool { var l = earLayout; change(&l); return l.showsEarLyrics }
        expectEqual([earLayout.showsEarLyrics, earLyrics { $0.isExpanded = true }, earLyrics { $0.isCollapsed = true },
                     earLyrics { $0.hasTrack = false }, earLyrics { $0.isAdBreak = true }],
                    [true, false, false, false, false], "耳朵歌词: 只在稳态画,展开、收起、没曲目、广告时不画")
        // 歌词耳朵与音浪并存(05 章决策 165):音浪画在外沿,歌词槽扣掉音浪那一截;只有播放控制让位。
        // 音浪宽 16、歌词挨音浪 10(别的模块 5)、朝刘海内缩 6 住在 app target,下面「耳朵歌词 + 音浪(契约)」钉着取值处读的是同一份常量。
        let eqBars: CGFloat = 16, eqSpacing: CGFloat = 10, moduleEqSpacing: CGFloat = 5, notchInset: CGFloat = 6
        expectEqual([EQ.draws(showsEqualizer: true, onThisEar: true, yieldsToModule: false),
                     EQ.draws(showsEqualizer: true, onThisEar: true, yieldsToModule: true),
                     EQ.draws(showsEqualizer: true, onThisEar: false, yieldsToModule: false),
                     EQ.draws(showsEqualizer: false, onThisEar: true, yieldsToModule: false)],
                    [true, false, false, false],
                    "耳朵歌词 + 音浪: 歌词耳朵配着音浪时两样都画;播放控制让位;音浪在另一侧或关着时这只耳朵不画")
        let eqSpace = EQ.allowance(draws: true, barsWidth: eqBars, spacing: eqSpacing)
        let earAt362 = earLayout.earWidth(cardWidth: earLayout.cardWidth)
        expectEqual([eqSpace, EQ.allowance(draws: false, barsWidth: eqBars, spacing: eqSpacing),
                     EQ.slotWidth(earWidth: earAt362, notchInset: notchInset, allowance: eqSpace),
                     EQ.slotWidth(earWidth: earAt362, notchInset: notchInset, allowance: 0),
                     EQ.slotWidth(earWidth: 20, notchInset: notchInset, allowance: eqSpace)],
                    [26, 0, 49.5, 75.5, 0],
                    "耳朵歌词 + 音浪: 设定 362 时歌词槽 81.5 − 6 − 26 = 49.5(没音浪 75.5),耳朵窄过音浪时槽宽停在 0")
        // 宽度下限 = 模块下限 + 音浪占位 + 内缩:歌词跑马灯 0 + 26 + 6 = 32,播放控制 48 + 0 + 6;
        // 顶行歌词时歌名耳 64 + 21、「下一句」耳 64 + 26,朝歌词那一侧缩 10(`NotchTopRowLyrics.earWidth`)= 95 / 100。
        func earFloor(content: CGFloat, yields: Bool, spacing: CGFloat = eqSpacing) -> CGFloat {
            content + EQ.allowance(draws: EQ.draws(showsEqualizer: true, onThisEar: true, yieldsToModule: yields),
                                   barsWidth: eqBars, spacing: spacing)
        }
        expectEqual([earFloor(content: 0, yields: false) + notchInset,
                     NotchTopRowLyrics.earWidth(leftContent: earFloor(content: 64, yields: false, spacing: moduleEqSpacing), rightContent: 0),
                     NotchTopRowLyrics.earWidth(leftContent: earFloor(content: 64, yields: false), rightContent: 0),
                     earFloor(content: 48, yields: true) + notchInset],
                    [32, 95, 100, 54], "耳朵歌词 + 音浪: 歌词耳朵的宽度下限把音浪和 10pt 间距算进去,歌名照旧 5pt,播放控制照旧不算")
        func app(_ path: String) -> String {
            (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("lyrimuse/" + path), encoding: .utf8)) ?? ""
        }
        let controller = app("UI/NotchLyricsWindowController.swift"), topRowView = app("UI/NotchLyricsView+TopRow.swift")
        let settings = app("Settings/AppSettings.swift"), preview = app("UI/NotchPreviewChrome.swift")
        let occupancy = app("MenuBar/MenuBarCenterLyrics.swift")
        let recompute = sourceBody("private func recomputeGeometry(animate: Bool)", in: controller)
        expectEqual(sourceHas(recompute, "if placement == .topRow {\nlet fit = NotchTopRowLyrics.fit(\nsteadyWidth: steadyWidth,")
                    && sourceHas(recompute, "cardPadding: NotchMetrics.cardHorizontalPadding, notchWidth: NotchTopRowLyrics.lineGap(notchWidth: geo.notchWidth, islandEarGap: geo.island.earGap),\niconInset: topRowIconInset(left: leftEarModule, right: rightEarModule))\nsteadyWidth = fit.cardWidth")
                    && sourceHas(controller, "let newExpanded = NotchWidthBounds.expandedWidth(\nsteady: steadyWidth,"), true,
                    "顶行歌词(契约): 真窗口稳态宽按设定、只抬到放得下歌词,展开宽在稳态宽上取")
        expectEqual(sourceHas(occupancy, "let occupied = Self.occupiedSpan(on: screen, notch: Self.yieldRange(of: screen))")
                    && sourceHas(occupancy, "func setNeed(_ next: MenuBarOccupancyReads.Need?, client: ObjectIdentifier) {"), true,
                    "菜单栏正中歌词(契约): 两侧占用照旧自己登记、自己读")
        // 灵动岛宽度不按菜单栏占用收窄(05 章决策 162):灵动岛这一侧的源码一处都不登记、不读菜单栏占用。
        let notchDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        let notchSources = ((try? FileManager.default.contentsOfDirectory(atPath: notchDir.path)) ?? [])
            .filter { $0.hasPrefix("Notch") && $0.hasSuffix(".swift") }.sorted()
            + ["../MenuBar/MenuBarPanelQuickSettings.swift", "../SettingsView.swift"]
        let readsOccupancy = notchSources.filter { name in
            let text = app("UI/" + name)
            return ["MenuBarOccupancy", "occupiedSpan(", "usableSpan("].contains { sourceBytes(text, contain: $0) }
        }
        expectEqual([notchSources.count > 20 ? "ok" : "\(notchSources.count)"] + readsOccupancy, ["ok"],
                    "灵动岛宽度(守卫): 灵动岛、编辑台、快捷面板都不登记也不读菜单栏两侧占用,宽度按设定画")
        expectEqual(sourceHas(controller, "setting: lyricsPlacement.presentation(currentLineInEar: currentLineInEar) == .belowRow,")
                    && sourceHas(controller, "if notchHeight > 0, !ignoresNotchForDebug,"), true,
                    "顶行歌词(契约): 下面的歌词行只在「下方」那档画;调试开关按无刘海几何摆")
        expectEqual(sourceHas(topRowView, "Spacer(minLength: 0).frame(width: controller.cardLayout.topRowGap)")
                    && sourceHas(topRowView, "}\n }\n .modifier(NotchCardLayerActive(active: controller.showsTopRowLyrics))")
                    && sourceHas(topRowView, "atMinimumWidth: controller.isEarAtMinimumWidth(side) && !controller.placesLyricsInTopRow && !yieldsToIsland)"), true,
                    "顶行歌词(契约): 顶行空当跟耳宽同一份,那一句只切透明度,音浪贴外缘")
        // 「中间」这首被收掉时(topRowLyricsWidth = 0)下限仍是为那一句抬过的,按配置判、不按此刻画没画(05 章决策 185)。
        expectEqual([sourceHas(app("UI/NotchChromeSource.swift"), "var placesLyricsInTopRow: Bool {\n let settings = lookSettings\n return settings.notchLyricsPlacement.presentation(currentLineInEar: NotchEarModule.currentLineInEar(\n left: settings.notchLeftEar, right: settings.notchRightEar)) == .topRow\n }"),
                     sourceHas(controller, "if lyricsPlacement.presentation(currentLineInEar: currentLineInEar) == .topRow {\n earBasedFloor = max(earBasedFloor, NotchTopRowLyrics.minimumCardWidth("),
                     sourceHas(controller, "lyricsPlacement: settings.notchLyricsPlacement, centeredControls: sizing.centeredControls)"),
                     topRowView.contains("&& !controller.showsTopRowLyrics)")],
                    [true, true, true, false],
                    "中间档音浪(契约): 「中间」时音浪独占耳朵一律不按「顶在下限」居中,判据跟抬下限读同一份设置,这首被收掉、中间空着也贴外缘")
        expectEqual(sourceHas(preview, "return NotchTopRowLyrics.fit(steadyWidth: steadyWidth, earWidth: ear,\n cardPadding: NotchMetrics.cardHorizontalPadding, notchWidth: yieldsToIsland ? topRowLineGap : notchWidth,\niconInset: topRowIconInset(left: s.notchLeftEar, right: s.notchRightEar))"), true,
                    "顶行歌词(契约): 编辑台预览同一套公式,刘海宽一样扣")
        let chromeSource = app("UI/NotchChromeSource.swift")
        let topRowBody = sourceBody("func topRow(leftEarWidth: CGFloat, rightEarWidth: CGFloat) -> some View {", in: topRowView)
        expectEqual([sourceHas(controller, "contentTopInset: contentTopInset, textEarWidth: NotchTopRowLyrics.textEarWidth, innerInset: 0,\n leftAdIconWidth: adIconWidth)\nreturn NotchTopRowLyrics.earWidth(leftContent: sides.left, rightContent: sides.right)"),
                     sourceHas(controller, "+ equalizerAllowance(forEar: .left, module: leftEar)\n+ innerInset")
                        && sourceHas(controller, "+ equalizerAllowance(forEar: .right, module: rightEar)\n+ innerInset"),
                     sourceHas(chromeSource, "var earInnerInset: CGFloat {\nshowsTopRowLyrics ? NotchTopRowLyrics.earLyricGap : NotchMetrics.earNotchInset\n}"),
                     sourceHas(topRowBody, ".padding(.trailing, controller.earInnerInset)\n.frame(width: leftEarWidth)")
                        && sourceHas(topRowBody, ".padding(.leading, controller.earInnerInset)"),
                     topRowBody.contains("NotchMetrics.earNotchInset"),
                     sourceHas(controller, "notchInset: earInnerInset, allowance: Self.equalizerSpace(drawn: drawn, module: module))"),
                     sourceHas(chromeSource, "static let artworkLyricSpacing: CGFloat = 10") && NotchTopRowLyrics.earLyricGap == 10],
                    [true, true, true, true, false, true, true],
                    "中间档耳朵(契约): 耳宽按模块连音浪加 10 算,顶行渲染画着「中间」那一句时两耳朝里缩 10、平时 6,debug/state 同一份;10 跟下方歌词行封面间距一致")
        // 三处间距(05 章决策 177):「两耳」档歌词挨音浪 10、别的模块 5;「下方」档稳态歌词行左右 10 跟两耳外沿对齐、展开那份照旧 16;
        // 广告期间左耳的喇叭进「中间」档耳宽,不压进那 10pt 的空。
        let moduleDisplay = app("UI/NotchModuleDisplay.swift"), gapRowSrc = app("UI/NotchLyricsView+LyricRow.swift")
        let cardView = app("UI/NotchLyricsView.swift")
        // 「中间」那一句定宽(歌词段加刘海),挂在 ZStack 外面的 overlay 上;做子视图会把收起态的 ZStack 撑宽、整卡右移(05 章决策 185)。
        let cardZStack = sourceBody("ZStack(alignment: .top) {", in: sourceBody("var body: some View {", in: cardView))
        expectEqual(sourceHas(topRowBody, "let inline = controller.isExpanded && controller.usesInlineHeader")
                    && sourceHas(topRowBody, ".frame(width: inline ? controller.earArtworkSide : nil)\nif inline { trackInfoTextStack }")
                    && sourceHas(topRowBody, "if inline {\ninlineQuickActions\n} else if rightModule != .none {"), true,
                    "只有展开时合并顶行，歌名紧跟封面，快捷键在音浪内侧")
        let glass = app("Settings/SettingsDesignSystem.swift")
        let styles = app("UI/OverlayGlassIntensity.swift")
        expectEqual(sourceHas(styles, "case .clear: return .ultraThin\ncase .regular: return .thick")
                    && sourceHas(glass, "case .ultraThin: return .clear\n")
                    && sourceHas(glass, "case .thick: return .regular\n")
                    && sourceHas(glass, "Color.clear.glassEffect(contrast == .increased ? Glass.regular : intensity.glass, in: shape)")
                    && sourceHas(glass, "if reduceTransparency {\nshape.fill("), true,
                    "清透和标准使用原生玻璃，遵守增强对比度及降低透明度设置")
        let glassCall = "LyricsPanelGlass(shape: shape, style: glassStyle,"
        let panelGlass = sourceBody("struct LyricsPanelGlass<S: Shape>: View", in: glass)
        expectEqual(sourceHas(glass, "let view = LivePanelGlassView()")
                    && sourceHas(glass, "class LivePanelGlassView: NSGlassEffectView")
                    && sourceHas(glass, "let material: NSGlassEffectView.Style = style == .clear ? .clear : .regular")
                    && sourceHas(panelGlass, "if #available(macOS 26.0, *), !reduceTransparency")
                    && sourceHas(panelGlass, "style: increased ? .regular : style")
                    && sourceHas(panelGlass, ".padding(.top, extendsAboveCard ? -(radius + 24) : 0)")
                    && sourceHas(moduleDisplay, "radius: corner, extendsAboveCard: true")
                    && sourceHas(moduleDisplay, "NotchCardOutlineReader(outline: outline) { shape in\nlet corner = shape.cornerMetrics(in: CGRect(origin: .zero, size: size)).radius")
                    && !panelGlass.contains("onHover"), true,
                    "系统玻璃独立合成，折射的顶边移出内凹肩角，保留底部圆角和辅助功能")
        let liveGlass = sourceBody("class LivePanelGlassView: NSGlassEffectView", in: glass)
        expectEqual(sourceHas(liveGlass, "window is NotchLyricsWindow || window is LyricsOverlayWindow")
                    && sourceHas(liveGlass, "window.publisher(for: \\.isVisible")
                    && sourceHas(liveGlass, "window.isVisible, window.occlusionState.contains(.visible)")
                    && sourceHas(liveGlass, "liveRefresh, alphaValue > 0, !isHiddenOrHasHiddenAncestor")
                    && sourceHas(liveGlass, "layer.removeAnimation(forKey: Self.refreshKey)")
                    && sourceHas(liveGlass, "CABasicAnimation(keyPath: \"opacity\")")
                    && sourceHas(liveGlass, "refresh.isAdditive = true")
                    && !["Timer(", "displayLink(", "setFrame(", "NSEvent", "onHover"].contains(where: liveGlass.contains), true,
                    "实时刷新只作用于可见歌词窗口的玻璃层，不需要鼠标、计时器或逐帧移动窗口")
        expectEqual(sourceHas(panelGlass, "strength: standard && !increased ? opacity * tuning.blur / 100 : opacity")
                    && sourceHas(panelGlass, "if standard && tuning.dim > 0")
                    && sourceHas(panelGlass, ".opacity(opacity * tuning.dim / 100)")
                    && sourceHas(app("UI/NotchSettingsRows.swift"), "LyricsGlassControls(style: settings.notchGlassStyle, tuning: $settings.notchGlassTuning)")
                    && sourceHas(app("UI/NotchPlayback.swift"), "s.$notchGlassTuning.removeDuplicates()")
                    && sourceHas(app("UI/NotchSettingsRows.swift"), "settings.notchGlassTuning = .init()"), true,
                    "透明度同时作用于玻璃和变暗层，模糊与变暗只作用于标准玻璃")
        let frosted = sourceBody("struct PanelFrostedView: NSViewRepresentable", in: glass)
        expectEqual(sourceHas(panelGlass, "if style == .frosted && !increased")
                    && sourceHas(panelGlass, "PanelFrostedView(strength: opacity)")
                    && sourceHas(frosted, "view.blendingMode = .behindWindow")
                    && sourceHas(frosted, "view.material = .underWindowBackground")
                    && sourceHas(frosted, "view.state = .active"), true,
                    "磨砂直接使用系统跨窗口材质，窗口非活动时仍然取景")
        expectEqual(sourceHas(moduleDisplay, glassCall) && sourceHas(app("UI/NotchPresetSettingsRows.swift"), glassCall)
                    && !moduleDisplay.contains("NSVisualEffectView") && !cardView.contains("NotchLiveBackdrop")
                    && sourceHas(app("UI/NotchPlayback.swift"), "s.$notchGlassStyle.removeDuplicates().sink { [weak self] in self?.notchGlassStyle = $0 }"), true,
                    "预设和实窗跟随选择，玻璃直接采样窗口后方，不再叠第二层模糊")
        expectEqual([cardZStack.isEmpty, cardZStack.contains("topRowLyrics"),
                     sourceHas(cardView, ".overlay(alignment: .top) {\n if controller.topRowLyricsWidth > 0, controller.hasTrack {\n topRowLyrics\n .opacity(revealContentOpacity)\n }\n }")],
                    [false, false, true],
                    "中间档收起(契约): 「中间」那一句是顶部居中的 overlay、不是 ZStack 的子视图,收起态卡片比它窄时不撑宽、不右移")
        expectEqual([sourceHas(chromeSource, "static let earLyricWaveSpacing: CGFloat = NotchTopRowLyrics.earLyricGap"),
                     sourceHas(moduleDisplay, "var equalizerSpacing: CGFloat { earLyric != nil ? NotchMetrics.earLyricWaveSpacing : NotchMetrics.earWaveSpacing }"),
                     sourceHas(topRowBody, "HStack(spacing: inline ? CGFloat(NotchQuickAction.headerSpacing) :\n (controller.isAdBreakNow ? NotchMetrics.earWaveSpacing : leftModule.equalizerSpacing)) {")
                        && sourceHas(topRowBody, "HStack(spacing: rightModule.equalizerSpacing) {"),
                     topRowBody.contains("HStack(spacing: NotchMetrics.earWaveSpacing)")],
                    [true, true, true, false],
                    "两耳档间距(契约): 歌词模块挨音浪 10(同「中间」那一句跟耳朵的空),别的模块和广告喇叭 5;渲染、宽度下限、debug/state 读同一份")
        expectEqual([sourceHas(chromeSource, "static func lyricRowInset(expanded: Bool) -> CGFloat { expanded ? expandedContentInset : cardHorizontalPadding }"),
                     sourceHas(gapRowSrc, "NotchTransientHost(tint: accentOrWhite, inset: NotchMetrics.lyricRowInset(expanded: expanded)) {\n lyricRowContent(reportsWidth: reportsWidth, expanded: expanded)")
                        && sourceHas(gapRowSrc, "if playback.lyricRowArtworkPosition == .right { lyricRowArtwork }\n }\n .padding(.horizontal, NotchMetrics.lyricRowInset(expanded: expanded))"),
                     gapRowSrc.contains("expandedContentInset"),
                     sourceHas(cardView, "lyricRow(reportsWidth: reportsLineLayout, expanded: false)\n .frame(width: controller.steadyCardWidth, height: controller.lyricRowHeight)")
                        && sourceHas(cardView, "lyricRow(reportsWidth: reportsLineLayout && !controller.showsLyrics, expanded: true)\n .frame(width: controller.expandedCardWidth, height: controller.lyricRowHeight)"),
                     sourceHas(cardView, "NotchTransientHost(tint: accentOrWhite, inset: NotchMetrics.lyricRowInset(expanded: false)) { Color.clear }\n .frame(width: controller.steadyCardWidth"),
                     sourceHas(cardView, "|| NotchMetrics.lyricRowInset(expanded: false) != NotchMetrics.lyricRowInset(expanded: true)"),
                     sourceHas(app("UI/NotchTransientCenter.swift"), ".padding(.horizontal, inset)\n }\n")],
                    [true, true, false, true, true, true, true],
                    "下方档歌词行(契约): 稳态那份左右 10 跟两耳外沿对齐、展开那份 16 跟展开那一列对齐,横幅跟它盖住的那一格同一份;两份落点不同,收放时错开淡入淡出")
        let glyphSrc = sourceBody("struct NotchEarAdIconGlyphs: View {", in: topRowView)
        expectEqual([sourceHas(controller, "let left = max(content(leftEar), leftAdIconWidth)\n + equalizerAllowance(forEar: .left, module: leftEar)"),
                     sourceHas(controller, "contentTopInset: contentTopInset, textEarWidth: NotchTopRowLyrics.textEarWidth, innerInset: 0,\n leftAdIconWidth: adIconWidth)"),
                     sourceHas(recompute, "let adIconWidth = adEarIconHint.map { NotchEarAdIconGlyphs.width(contentTopInset: geo.notchHeight, withSkipHint: $0) } ?? 0")
                        && sourceHas(recompute, "equalizerEar: equalizerEar, contentTopInset: geo.notchHeight,\n adIconWidth: adIconWidth),"),
                     sourceHas(controller, ".combineLatest(YouTubeMusicAdSkipCenter.shared.$adSkipAvailable)\n .map { isAd, skippable in isAd ? skippable : nil }")
                        && sourceHas(controller, "self.adEarIconHint = hint\n self.recomputeGeometry(animate: false)"),
                     sourceHas(preview, "equalizerEar: s.notchEqualizerEar, contentTopInset: contentTopInset, adIconWidth: adIconWidth)"),
                     sourceHas(glyphSrc, "let width = NSHostingController(rootView: Self(side: side, hint: withSkipHint))"),
                     sourceHas(controller, "\"topRowAdIconWidth\": topRowAdIconWidth,"),
                     sourceHas(preview, "var topRowLyricsWidth: CGFloat { topRowFit(steadyWidth: steadyCardWidth)?.lyricWidth ?? 0 }")
                        && sourceHas(notchStageSource { app("UI/" + $0) }, "return topRowFit(steadyWidth: width, yieldsToIsland: yieldsToIsland)?.cardWidth ?? width")],
                    [true, true, true, true, true, true, true, true],
                    "广告喇叭留位(契约): 广告期间左耳按喇叭(连「可跳过」提示)和原模块较宽的留位,量的是渲染同一个视图;广告态、提示一变就重算几何,编辑台同一份(卡片宽同真窗口取 fit.cardWidth,歌词段和卡片按同一份宽)")
        // 喇叭 19 / 带提示 34(刘海高 33 时实测)换掉各种左耳模块,两侧的空都不小于 10。
        var adGapMisses: [String] = []
        for module in earContents {
            for ad: CGFloat in [15, 19, 34] {
                for right in earContents {
                    let left = max(module, ad)
                    let ear = NotchTopRowLyrics.earWidth(leftContent: left, rightContent: right)
                    if ear - left < NotchTopRowLyrics.earLyricGap || ear - right < NotchTopRowLyrics.earLyricGap { adGapMisses.append("\(module)/\(ad)/\(right)") }
                }
            }
        }
        expectEqual(adGapMisses, [], "广告喇叭留位(扫表): 喇叭换掉左耳模块后,两侧的空仍不小于 10")
        let acrossBody = sourceBody("private var acrossNotchLyrics: some View {", in: topRowView)
        expectEqual([sourceHas(topRowView, "} else if controller.notchWidth > 0 {\n acrossNotchLyrics\n } else {\n singleLyricLine()\n .frame(width: controller.topRowLyricsWidth, height: controller.contentTopInset)\n }"),
                     sourceHas(acrossBody, "singleLyricLine()\n .frame(width: frame.width, height: height)\n .offset(x: shift)\n .frame(width: width, height: height, alignment: .leading)"),
                     sourceHas(acrossBody, "segment(width: segments.left, shift: frame.x, leading: Self.segmentBleed,\n trailing: min(0, frame.leftEnd - segments.left))\n Color.clear.frame(width: controller.notchWidth)\n segment(width: segments.right, shift: frame.x - frame.leftEnd, leading: 0, trailing: Self.segmentBleed)"),
                     sourceHas(topRowView, "let boundaries = NotchTopRowAcrossNotch.boundaries(words: pieces) {\n MenuBarMarqueeRenderer.width(of: $0, font: font, lineRightToLeft: rightToLeft)"),
                     sourceHas(topRowView, "alignment: Self.lyricSide(playback.mainLyricAlignment), rightToLeft: rightToLeft, shiftLimit: font.pointSize)")],
                    [true, true, true, true, true],
                    "跨刘海(契约): 无刘海照旧一份定宽;有刘海时同一句画两份、同宽同位,左段露到 leftEnd、右段从 leftEnd 接着露,刘海那截空着;量缝跟画字同一种量法、同一个对齐")
        // ♪ 跟间奏三点一样当一段不拆的量,居中时不被刘海劈开(05 章决策 185)。
        let lineFrameBody = sourceBody("private func topRowLineFrame(bandWidth: CGFloat, split: CGFloat)", in: topRowView)
        expectEqual([sourceHas(lineFrameBody, "} else if !isIdleNoTrack, playback.rawGapWindow != nil {\n let dots = playback.mainFontSize * (3 * Self.gapDotSizeRatio + 2 * Self.gapDotSpacingRatio)\n return NotchTopRowAcrossNotch.unbreakableFrame(bandWidth: bandWidth, split: split, width: dots,"),
                     sourceHas(lineFrameBody, "} else if !isIdleNoTrack {\n let note = MenuBarMarqueeRenderer.width(of: \"♪\", font: font, lineRightToLeft: false)\n return NotchTopRowAcrossNotch.unbreakableFrame(bandWidth: bandWidth, split: split, width: note,"),
                     sourceHas(app("UI/NotchLyricsView+LyricRow.swift"), "} else {\n Text(isIdleNoTrack ? \"\" : \"♪\")")],
                    [true, true, true],
                    "跨刘海(契约): 间奏三点和 ♪ 都当一段不拆的量,判据跟主行末尾那几支一样")
        var noteSplits: [String] = []
        for side in [LyricDuet.Side.leading, .center, .trailing] {
            for (band, split) in [(CGFloat(145), CGFloat(72.5)), (241, 120.5), (160, 60), (120, 60)] {
                for w: CGFloat in [6.4, 10, 13, 17] {
                    let f = X.unbreakableFrame(bandWidth: band, split: split, width: w, alignment: side)
                    let natural: CGFloat = side == .leading ? 0 : side == .center ? (band - w) / 2 : band - w
                    let start = natural + f.x
                    let straddles = start < f.leftEnd - 0.001 && start + w > f.leftEnd + 0.001
                    let fits = f.width == band && start >= -0.001 && start + w <= band + 0.001
                    if straddles || !fits { noteSplits.append("\(side.rawValue)/\(Int(band))/\(w)") }
                }
            }
        }
        expectEqual(noteSplits, [], "跨刘海(不劈占位): 一段不拆的占位三种对齐、几种带宽和字号下都不跨刘海边,也不出带")
        expectEqual(X.unbreakableFrame(bandWidth: 145, split: 72.5, width: 13, alignment: .center).x.magnitude, 6.5,
                    "跨刘海(不劈占位): 居中 13pt 的 ♪ 正好挪半个自己的宽,整个落到刘海一侧")
        // 量缝用的状态文字跟主行状态分支同序同判据:两边按顺序列出条件,一处改了另一处没跟就红。
        let rowSrcForStatus = app("UI/NotchLyricsView+LyricRow.swift")
        func conditions(_ body: String, prefix: String) -> [String] {
            body.components(separatedBy: "\n").compactMap { line -> String? in
                let t = line.trimmingCharacters(in: .whitespaces)
                guard t.hasPrefix(prefix), let brace = t.range(of: " {", options: .backwards) else { return nil }
                return String(t[t.index(t.startIndex, offsetBy: prefix.count)..<brace.lowerBound])
            }
        }
        let contentConds = Array(conditions(sourceBody("private func lyricContent(layerActive: Bool) -> some View", in: rowSrcForStatus),
                                            prefix: "if ").prefix(1)
            + conditions(sourceBody("private func lyricContent(layerActive: Bool) -> some View", in: rowSrcForStatus),
                         prefix: "} else if ").prefix(6))
        let statusConds = conditions(sourceBody("var topRowStatusText: String? {", in: rowSrcForStatus), prefix: "if ")
            .filter { !$0.hasPrefix("let ") }
        expectEqual([statusConds.count, contentConds.count], [7, 7], "跨刘海(契约): 量缝用的状态文字和主行各列出 7 支状态")
        expectEqual(statusConds, contentConds, "跨刘海(契约): 量缝用的状态文字跟主行状态分支同序同判据")
        let display = app("UI/NotchModuleDisplay.swift"), stage = app("UI/NotchEditorStage.swift")
        let settingsRows = app("UI/NotchSettingsRows.swift"), debugLinks = app("Settings/DebugDeepLinks.swift")
        expectEqual(sourceHas(settings, "case lyrics\n case currentLine\n case nextLine\n case none\n}")
                    && sourceHas(settings, "notchLeftEar = defaults.string(forKey: Keys.notchLeftEar)\n .flatMap(NotchEarModule.init(rawValue:)) ?? Self.defaultNotchLeftEar")
                    && sourceHas(settings, "notchRightEar = defaults.string(forKey: Keys.notchRightEar)\n .flatMap(NotchEarModule.init(rawValue:)) ?? Self.defaultNotchRightEar")
                    && sourceHas(settings, "didSet { defaults.set(notchLeftEar.rawValue, forKey: Keys.notchLeftEar) }"), true,
                    "耳朵歌词(契约): 歌词、当前句、下一句按 rawValue 存取,认不出的值退回默认,「不显示」仍排最后")
        expectEqual(sourceHas(display, "case .lyrics: return .alternating\n case .currentLine: return .current\n case .nextLine: return .next")
                    && sourceHas(display, "var yieldsEqualizer: Bool { self == .controls }")
                    && sourceHas(display, "NotchEarEqualizer.draws(showsEqualizer: showsEqualizer, onThisEar: equalizerEar == side, yieldsToModule: yieldsEqualizer)")
                    && sourceHas(display, "case .none, .title, .artist, .album, .lyrics, .currentLine, .nextLine: return 0")
                    && sourceHas(controller, "equalizerSpace(drawn: module.drawsEqualizer(showsEqualizer: showsEqualizer, equalizerEar: equalizerEar, side: ear),\n module: module)")
                    && sourceHas(controller, "NotchEarEqualizer.allowance(draws: drawn, barsWidth: EqualizerBars.width, spacing: module.equalizerSpacing)")
                    && sourceHas(controller, "case .title, .artist, .album, .lyrics, .currentLine, .nextLine: floor = textEarWidth")
                    && sourceHas(controller, "\"leftEarSlotWidth\": steadyEarSlotWidth(.left), \"rightEarSlotWidth\": steadyEarSlotWidth(.right),")
                    && sourceHas(app("UI/NotchChromeSource.swift"), "static let earNotchInset: CGFloat = NotchEarMetrics.innerInset") && NotchEarMetrics.innerInset == 6
                    && sourceHas(app("UI/NotchChromeSource.swift"), "static let earWaveSpacing: CGFloat = 5")
                    && sourceHas(topRowView, "-> Bool {\n module.drawsEqualizer(showsEqualizer: controller.showsEqualizer, equalizerEar: controller.equalizerEar, side: side)\n }")
                    && sourceHas(stage, "guard module.drawsEqualizer(showsEqualizer: settings.notchShowsEqualizer, equalizerEar: settings.notchEqualizerEar,\n side: side == .left ? .left : .right) else { return module.displayName }"), true,
                    "耳朵歌词 + 音浪(契约): 只有播放控制让位音浪,渲染、宽度下限、工具栏摘要、debug/state 读同一个判据;下限按跑马灯给 0,顶行歌词时同文字给 64")
        // 音浪在耳朵 HStack 里、歌词视图外面:两耳轮流换句(歌词图层行原地开始填色)时音浪不跟着动,
        // 画不画只看这只耳朵配的模块,不看它此刻是当前句还是下一句。
        let earLyricBody = sourceBody("private func earLyricLine(alignment: Alignment)", in: topRowView)
        expectEqual([!earLyricBody.isEmpty, earLyricBody.contains("equalizer"), earLyricBody.contains("Equalizer")]
                    + [sourceHas(topRowView, "let equalizerOnLeft = !isIdleNoTrack && !collapsed && showsEqualizer(on: .left, module: playback.leftEar)"),
                       sourceHas(topRowView, "let equalizerOnRight = !isIdleNoTrack && (collapsed || showsEqualizer(on: .right, module: playback.rightEar))"),
                       sourceHas(topRowView, "if equalizerOnLeft {\n equalizerBars.padding(.trailing, left.gap)\n }"),
                       sourceHas(topRowView, "earContent(rightModule, alignment: .trailing)\n }\n if equalizerOnRight {\n equalizerBars.padding(.leading, right.gap)\n }")],
                    [true, false, false, true, true, true, true],
                    "耳朵歌词 + 音浪(契约): 音浪排在耳朵外沿、歌词视图之外,按配置的模块判、不看轮流到哪一句,换句时不动")
        expectEqual(sourceHas(topRowView, "case .lyrics, .currentLine, .nextLine:\n earLyricLine(alignment: alignment)")
                    && sourceHas(topRowView, "let side = playback.earLyricsAlignment.side(leftEar: leftEar)")
                    && sourceHas(topRowView, ".modifier(NotchCardLayerActive(active: controller.showsEarLyrics))")
                    && sourceHas(topRowView, "let leftModule: NotchEarModule = collapsed ? .artwork : playback.leftEar")
                    && sourceHas(topRowView, "let rightModule: NotchEarModule = collapsed ? .none : playback.rightEar"), true,
                    "耳朵歌词(契约): 歌词耳朵放得下时按「耳朵里对齐」靠边,只在稳态显示(只切透明度),收起态耳朵不按配置画")
        let notchFeedSrc = app("UI/NotchPlayback.swift"), lyricRowSrc = app("UI/NotchLyricsView+LyricRow.swift")
        expectEqual(sourceHas(notchFeedSrc, "let line = NotchEarLyricLines.followingLine(lyrics, secondary: secondary)\n return karaoke ? line : line?.lineLevel\n }\n .gated(by: live, assign: \\.followingLine, on: self)")
                    && sourceHas(topRowView, "let line = kind == .current ? playback.displayLine : playback.followingLine")
                    && !lyricRowSrc.contains("playback.nextLineText") && !topRowView.contains("playback.nextLineText"), true,
                    "耳朵歌词(契约): 耳朵「下一句」读不跟副行去重的那一份,副行是「下一句」时右耳照样有字")
        expectEqual([LyricSecondaryLine.nextLine.expandedNextLine(next: "B", afterCompact: "C"),
                     LyricSecondaryLine.nextLine.expandedPreviewText(next: "B", afterCompact: "C")], ["B", nil],
                    "耳朵歌词: 副行「下一句」时展开预览留空、耳朵那份仍是下一句")
        expectEqual(sourceHas(controller, "setting: lyricsPlacement.presentation(currentLineInEar: currentLineInEar) == .belowRow,")
                    && sourceHas(controller, "let placement = lyricsPlacement.presentation(currentLineInEar: currentLineInEar)")
                    && sourceHas(controller, "if lyricsPlacement.presentation(currentLineInEar: currentLineInEar) == .topRow {")
                    && sourceHas(preview, "s.notchLyricsPlacement.presentation(\n currentLineInEar: NotchEarModule.currentLineInEar(left: s.notchLeftEar, right: s.notchRightEar))"), true,
                    "耳朵歌词(契约): 真窗口、编辑台的歌词行 / 顶行都按「耳朵里有没有当前句」去重")
        expectEqual(sourceHas(recompute, "let newSteady = Self.contentWidth(\nbaseWidth: baseContentWidth,")
                    && sourceHas(recompute, "var steadyWidth = geo.island.displayWidth(\nnewSteady,")
                    && !sourceHas(recompute, "lyricLine")
                    && sourceHas(stage, "chrome.steadyWidth(base: CGFloat(drawnBaseWidth))")
                    && sourceHas(app("UI/NotchPreviewChrome.swift"), "NotchLyricsWindowController.contentWidth(baseWidth: base, notchWidth: notchWidth,\n contentTopInset: contentTopInset, settings: settings)")
                    && sourceHas(stage, "return Double(NotchLyricsWindowController.contentWidth(baseWidth: CGFloat(baseWidth), notchWidth: geo?.notchWidth ?? 0,"), true,
                    "耳朵歌词(契约): 真窗口、编辑台、快捷面板读数的稳态宽都是设定宽过耳朵下限,耳朵里放没放歌词同一条路")
        expectEqual(sourceHas(settingsRows, "if location == .ears, let note = NotchEarModule.earLyricsNote(left: settings.notchLeftEar, right: settings.notchRightEar) {\n SettingsNote { Text(note) }")
                    && !settingsRows.contains("此项不生效")
                    && sourceHas(debugLinks, "if let module = leftEar.flatMap(NotchEarModule.init(rawValue:)) { AppSettings.shared.setNotchEarModule(module, left: true) }")
                    && sourceHas(debugLinks, "if let module = rightEar.flatMap(NotchEarModule.init(rawValue:)) { AppSettings.shared.setNotchEarModule(module, left: false) }"), true,
                    "耳朵歌词(契约): 歌词在耳朵里时「歌词放在」直接是耳朵档、下面一句说两耳组合,不再写「此项不生效」;调试深链能改左右耳,跟耳朵浮层走同一个方法")
        // 耳朵「歌词」两耳轮流(05 章决策 163)。
        expectEqual([NotchEarLyricLines.currentOnLeft(shownIndex: 0, lineIndex: nil, hasFollowingLine: true),
                     NotchEarLyricLines.currentOnLeft(shownIndex: 1, lineIndex: 0, hasFollowingLine: true),
                     NotchEarLyricLines.currentOnLeft(shownIndex: 2, lineIndex: 1, hasFollowingLine: false),
                     NotchEarLyricLines.currentOnLeft(shownIndex: 7, lineIndex: 7, hasFollowingLine: true)],
                    [true, false, true, false], "耳朵轮流: 偶数句在左耳、奇数句在右耳,认主行显示的那句(提前亮出的也算)")
        expectEqual([NotchEarLyricLines.currentOnLeft(shownIndex: nil, lineIndex: 3, hasFollowingLine: true),
                     NotchEarLyricLines.currentOnLeft(shownIndex: nil, lineIndex: 4, hasFollowingLine: true),
                     NotchEarLyricLines.currentOnLeft(shownIndex: nil, lineIndex: nil, hasFollowingLine: true),
                     NotchEarLyricLines.currentOnLeft(shownIndex: nil, lineIndex: nil, hasFollowingLine: false)],
                    [false, true, false, true],
                    "耳朵轮流: 间奏 / 前奏占位画在刚唱完那句的耳朵,接下来那句在它自己那侧;整首没有歌词时占位放左耳")
        let both = NotchEarLyricLines.resolve(left: .alternating, right: .alternating, currentOnLeft: true)
        let bothRight = NotchEarLyricLines.resolve(left: .alternating, right: .alternating, currentOnLeft: false)
        expectEqual([both.left, both.right, bothRight.left, bothRight.right], [.current, .next, .next, .current],
                    "耳朵轮流: 两耳都选歌词时一只画当前句、另一只画下一句,随序号对调")
        let mixed = [NotchEarLyricLines.resolve(left: .alternating, right: nil, currentOnLeft: false),
                     NotchEarLyricLines.resolve(left: nil, right: .alternating, currentOnLeft: true),
                     NotchEarLyricLines.resolve(left: .alternating, right: .current, currentOnLeft: true),
                     NotchEarLyricLines.resolve(left: .next, right: .alternating, currentOnLeft: true),
                     NotchEarLyricLines.resolve(left: .current, right: .next, currentOnLeft: false)]
        expectEqual(mixed.map { "\($0.left?.rawValue ?? "-")/\($0.right?.rawValue ?? "-")" },
                    ["current/-", "-/current", "next/current", "next/current", "current/next"],
                    "耳朵轮流: 只有一只耳朵选歌词时等同当前句,另一只已是当前句就补下一句,同一句不画两遍;不选歌词照旧")
        expectEqual([NotchEarLyricLines.showsCurrentLine(left: .alternating, right: nil), NotchEarLyricLines.showsCurrentLine(left: .next, right: .alternating),
                     NotchEarLyricLines.showsCurrentLine(left: .alternating, right: .alternating), NotchEarLyricLines.showsCurrentLine(left: .next, right: .next),
                     NotchEarLyricLines.showsCurrentLine(left: nil, right: nil), NotchEarLyricLines.alternates(left: .alternating, right: .current)],
                    [true, true, true, false, false, false], "耳朵轮流: 有歌词耳朵就有当前句,下面的歌词行照旧去重")
        do {
            // 整首扫一遍:每句从亮出到唱完只出现在它序号那一侧(偶左奇右),副行开 / 关两种取句都试;最后一句时等待那只耳朵空着。
            let yrc = "[3000,900](3000,900,0)L0\n[4000,900](4000,900,0)L1\n[5000,900](5000,900,0)L2\n"
                + "[16000,900](16000,900,0)L3\n[17000,900](17000,900,0)L4\n[18000,1500](18000,1500,0)L5\n"
            let engine = LyricsSyncEngine()
            engine.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc)
            var wrongSide: [String] = [], seenCurrent = Set<String>(), placeholderTicks = 0, lastNext: [String?] = []
            for secondary in [LyricSecondaryLine.off, .nextLine] {
                for ms in stride(from: 0, through: 22000, by: 50) {
                    let tick = engine.surfaceTick(.notch, atMs: ms, trackEndMs: 22000)
                    let current = secondary.displayedLine(compactLine: tick.compactLine, currentLine: tick.line)?.plainText
                    let next = secondary.expandedNextLine(next: tick.nextText, afterCompact: tick.compactNextText)
                    let ears = NotchEarLyricLines.resolve(left: .alternating, right: .alternating,
                                         currentOnLeft: NotchEarLyricLines.currentOnLeft(tick, secondary: secondary, showsCurrentLine: tick.line != nil))
                    let left = ears.left == .current ? current : next, right = ears.right == .current ? current : next
                    for (text, onLeft) in [(left, true), (right, false)] {
                        guard let text, let n = Int(text.dropFirst()) else { continue }
                        if (n % 2 == 0) != onLeft { wrongSide.append("\(secondary.rawValue)@\(ms) \(text)") }
                    }
                    if let current { seenCurrent.insert(current) }
                    if current == nil, next != nil { placeholderTicks += 1 }
                    if ms == 19000 { lastNext.append(next) }
                }
            }
            expectEqual(Array(wrongSide.prefix(3)), [], "耳朵轮流(整首): 每句从亮出到唱完都在它序号那一侧,换句时字不跨耳")
            expectEqual([seenCurrent.count == 6, placeholderTicks > 0, lastNext == [nil, nil]], [true, true, true],
                        "耳朵轮流(整首): 六句都轮到过当前句,前奏 / 长间奏有占位的拍子,最后一句时等待那只耳朵空着")
        }
        do {
            // 换句不跳(05 章决策 169):两耳轮流时,一只耳朵从「等着」变成「当前」的那一拍,画的还是同一句(同一个图层行原地转正);
            // 等着的那句跟它当上当前句时的整句逐字相同(规格只差停没停)。副行开 / 关两种取句都扫。
            let yrc = "[3000,900](3000,450,0)A(3450,450,0)0\n[4000,900](4000,900,0)L1\n[5000,900](5000,900,0)L2\n"
                + "[16000,900](16000,900,0)L3\n[17000,900](17000,900,0)L4\n[18000,1500](18000,1500,0)L5\n"
            let engine = LyricsSyncEngine()
            engine.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc)
            var jumps: [String] = [], mismatched: [String] = [], flips = 0
            for secondary in [LyricSecondaryLine.off, .nextLine] {
                var previous: (left: (String?, NotchLyricLineKind?), right: (String?, NotchLyricLineKind?))?
                var previousFollowing: SyncedLyricLine?
                for ms in stride(from: 0, through: 22000, by: 50) {
                    let tick = engine.surfaceTick(.notch, atMs: ms, trackEndMs: 22000)
                    let current = secondary.displayedLine(compactLine: tick.compactLine, currentLine: tick.line)
                    let following = NotchEarLyricLines.followingLine(tick, secondary: secondary)
                    if following?.plainText != secondary.expandedNextLine(next: tick.nextText, afterCompact: tick.compactNextText) {
                        mismatched.append("\(secondary.rawValue)@\(ms)")
                    }
                    let ears = NotchEarLyricLines.resolve(left: .alternating, right: .alternating,
                                         currentOnLeft: NotchEarLyricLines.currentOnLeft(tick, secondary: secondary, showsCurrentLine: tick.line != nil))
                    func text(_ kind: NotchLyricLineKind?) -> String? { kind == .current ? current?.plainText : following?.plainText }
                    let now = (left: (text(ears.left), ears.left), right: (text(ears.right), ears.right))
                    if let previous {
                        for (before, after) in [(previous.left, now.left), (previous.right, now.right)]
                        where before.1 == .next && after.1 == .current && after.0 != nil {
                            flips += 1
                            if before.0 != after.0 { jumps.append("\(secondary.rawValue)@\(ms) \(before.0 ?? "-")→\(after.0 ?? "-")") }
                            if previousFollowing?.words != current?.words { jumps.append("\(secondary.rawValue)@\(ms) words") }
                        }
                    }
                    previous = now
                    previousFollowing = following
                }
            }
            expectEqual([Array(jumps.prefix(3)), Array(mismatched.prefix(3))], [[], []],
                        "耳朵换句(整首): 等着的那句转正时还是同一句、逐字相同;等待句的整句跟下一句文字同一份")
            expectEqual(flips >= 8, true, "耳朵换句(整首): 两种取句各有好几次等待转正")
        }
        do {
            // 怎么动:等着的不滚不填色;当前句有逐字跟唱,没有逐字按时长配速,配不出时长交回单行视图。
            let window = LyricDisplayWindow(startMs: 1000, dwellMs: 3000)
            expectEqual([NotchEarLyricLines.motion(kind: .next, hasWords: true, window: window), NotchEarLyricLines.motion(kind: .next, hasWords: false, window: nil),
                         NotchEarLyricLines.motion(kind: .current, hasWords: true, window: nil), NotchEarLyricLines.motion(kind: .current, hasWords: false, window: window),
                         NotchEarLyricLines.motion(kind: .current, hasWords: false, window: nil)],
                        [.waiting, .waiting, .follow, .paced(window), nil],
                        "耳朵滚动: 没唱到的那句不滚;当前句逐字跟唱,整行歌词按显示时长配速(同菜单栏 / 悬浮歌词)")
            // 配速窗口从开唱算起:副行关着时提前亮出的那句在提前量里不滚,时长扣掉提前量。窗口只看时间戳,跟有没有逐字无关;
            // 用逐字歌词造出提前亮出(上一句 1.9 秒唱完、下一句 4 秒开唱)。
            let yrc = "[1000,900](1000,900,0)第一句\n[4000,4000](4000,4000,0)第二句很长很长很长很长\n[9000,900](9000,900,0)第三句\n"
            let engine = LyricsSyncEngine()
            engine.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc)
            let lead = engine.surfaceTick(.notch, atMs: 3_500, trackEndMs: 12_000)
            let sung = engine.surfaceTick(.notch, atMs: 4_500, trackEndMs: 12_000)
            let compactLead = NotchEarLyricLines.pacedWindow(lead, secondary: .off), compactSung = NotchEarLyricLines.pacedWindow(sung, secondary: .off)
            expectEqual([lead.compactLine?.plainText, compactLead.map { "\($0.startMs)" }, compactSung.map { "\($0.startMs)" },
                         NotchEarLyricLines.pacedWindow(sung, secondary: .nextLine).map { "\($0.startMs)/\($0.dwellMs ?? -1)" }],
                        ["第二句很长很长很长很长", "4000", "4000", "4000/5000"],
                        "耳朵滚动: 整行歌词的配速窗口从这一句开唱算起,提前亮出时也一样;副行开着时取正在唱的那段")
            expectEqual([compactLead == compactSung, (compactLead?.dwellMs ?? 0) > 0,
                         (compactLead?.dwellMs ?? 0) <= (lead.compactDwellMs ?? 0) - (lead.compactLeadInMs ?? 0) + 1],
                        [true, true, true], "耳朵滚动: 提前量里和开唱后是同一个窗口(不重起),时长 = 显示时长减提前量")
            expectEqual([LyricDisplayWindow.sung(startMs: 100, displayMs: 1000, leadInMs: 400).dwellMs,
                         LyricDisplayWindow.sung(startMs: 100, displayMs: 420, leadInMs: 400).dwellMs,
                         LyricDisplayWindow.sung(startMs: 100, displayMs: nil, leadInMs: 0).dwellMs],
                        [600, nil, nil], "耳朵滚动: 开唱窗口时长扣提前量,太短或不知道时为 nil(退回固定速度)")
        }
        do {
            // 「耳朵里对齐」:靠中间 = 左耳靠右、右耳靠左(加这一项之前的样子,默认);靠两侧 = 左耳靠左、右耳靠右。
            expectEqual([NotchEarLyricsAlignment.inner.side(leftEar: true), NotchEarLyricsAlignment.inner.side(leftEar: false), NotchEarLyricsAlignment.outer.side(leftEar: true), NotchEarLyricsAlignment.outer.side(leftEar: false)],
                        [.trailing, .leading, .leading, .trailing], "耳朵歌词对齐: 靠中间贴刘海一侧,靠两侧贴屏幕外侧")
            expectEqual([NotchEarLyricsAlignment.default, NotchEarLyricsAlignment(rawValue: "inner"), NotchEarLyricsAlignment(rawValue: "outer"), NotchEarLyricsAlignment(rawValue: "center")], [.inner, .inner, .outer, nil],
                        "耳朵歌词对齐: 默认靠中间,存 rawValue,认不出的值为 nil")
            let settingsSrc = app("Settings/AppSettings.swift"), rowsSrc = app("UI/NotchSettingsRows.swift")
            let rowSrc = app("UI/NotchLyricsView+LyricRow.swift"), topSrc = app("UI/NotchLyricsView+TopRow.swift")
            expectEqual([sourceHas(settingsSrc, "static let defaultNotchEarLyricsAlignment = NotchEarLyricsAlignment.default"),
                         sourceHas(settingsSrc, "notchEarLyricsAlignment = defaults.string(forKey: Keys.notchEarLyricsAlignment)\n .flatMap(NotchEarLyricsAlignment.init(rawValue:)) ?? Self.defaultNotchEarLyricsAlignment"),
                         sourceHas(app("SettingsView.swift"), "NotchLyricsAlignmentRow()\n if reach.earAlignment {\n CardDivider()\n NotchEarLyricsAlignmentRow()\n }")
                            && rowsSrc.components(separatedBy: "NotchEarLyricsAlignmentRow()").count == 1,
                         sourceHas(rowsSrc, "SettingsGlassTabPicker(selection: $settings.notchEarLyricsAlignment,\n options: NotchEarLyricsAlignment.allCases,"),
                         sourceHas(rowsSrc, "settings.notchEarLyricsAlignment = AppSettings.defaultNotchEarLyricsAlignment"),
                         sourceHas(app("UI/NotchPlayback.swift"), "s.$notchEarLyricsAlignment.removeDuplicates().sink { [weak self] in self?.earLyricsAlignment = $0 },"),
                         sourceHas(topSrc, "let side = playback.earLyricsAlignment.side(leftEar: leftEar)"),
                         sourceHas(rowSrc, "alignment: side,"),
                         sourceHas(app("Settings/DebugDeepLinks.swift"), "if let earLyricsAlignment { AppSettings.shared.notchEarLyricsAlignment = earLyricsAlignment }"),
                         sourceHas(app("UI/NotchLyricsWindowController.swift"), "\"earLyricsAlignment\": AppSettings.shared.notchEarLyricsAlignment.rawValue,")],
                        Array(repeating: true, count: 10),
                        "耳朵歌词对齐(契约): 存取与默认、只在「歌词行」组选了耳朵时有这一行(左右耳浮层不再各放一行)、恢复默认、渲染读同一份、调试深链与 debug/state")
            // 等着的那句(有逐字)跟当前句同一份颜色,只是停着;整行歌词的等待句不滚(still)、当前句按窗口配速。
            let earRow = sourceBody("func earLyricRow(_ line: SyncedLyricLine, kind: NotchLyricLineKind, side: LyricDuet.Side)", in: rowSrc)
            expectEqual([sourceHas(earRow, "base = karaokeUnsungColor(fg)\n fill = fg\n (paused, window, still, rainbow) = (motion == .waiting || !running || playback.currentLineFillSettled,"),
                         sourceHas(earRow, "case (.waiting, nil):"),
                         sourceHas(earRow, "(paused, window, still, rainbow) = (true, nil, true, false)"),
                         sourceHas(earRow, "case (.paced(let w), _):"),
                         sourceHas(earRow, "guard let motion = NotchEarLyricLines.motion(kind: kind, hasWords: words != nil, window: playback.displayLineWindow),"),
                         sourceHas(app("UI/NotchPlayback.swift"), ".map { lyrics, secondary in NotchEarLyricLines.pacedWindow(lyrics, secondary: secondary) }\n .gated(by: live, assign: \\.displayLineWindow, on: self),")],
                        Array(repeating: true, count: 6),
                        "耳朵滚动(契约): 等待句跟当前句同色只是停着;整行等待句不滚,当前整行句按开唱窗口配速")
            // 歌词行主行、顶行歌词、展开态(都走 `mainLyricLine`):没有逐字时间轴的句子跟耳朵里的当前句同一份配速规格,
            // 算不出窗口才退回固定速度的跑马灯;藏着的那一层停着。见 05 章决策 170。
            let mainLine = sourceBody("private func mainLyricLine(restingAlignment: Alignment, followAnchorX: CGFloat? = nil) -> some View", in: rowSrc)
            let pacedMain = sourceBody("private func pacedMainLine(restingAlignment: Alignment, layerActive: Bool) -> OverlayScrollingLyricRow.Spec?", in: rowSrc)
            expectEqual([sourceHas(mainLine, "layerKaraokeLine(words: words, layerActive: layerActive, restingAlignment: restingAlignment, followAnchorX: followAnchorX)\n } else if let spec = pacedMainLine(restingAlignment: restingAlignment, layerActive: layerActive) {\n earLyricRowView(spec)\n } else {\n LayerMarquee("),
                         sourceHas(pacedMain, "var spec = earLyricRow(line, kind: .current, side: Self.lyricSide(restingAlignment)) else { return nil }"),
                         sourceHas(pacedMain, "spec.paused = spec.paused || !layerActive"),
                         sourceHas(pacedMain, "spec.rainbowPaused = (spec.rainbowPaused ?? spec.paused) || !layerActive"),
                         sourceHas(topSrc, "} else if controller.notchWidth > 0 {\n acrossNotchLyrics\n } else {\n singleLyricLine()")
                            && sourceHas(topSrc, "func segment(width: CGFloat, shift: CGFloat, leading: CGFloat, trailing: CGFloat) -> some View {\n singleLyricLine()")],
                        Array(repeating: true, count: 5),
                        "歌词行滚动(契约): 主行 / 顶行 / 展开态没有逐字时间轴的句子按显示时长配速(同耳朵),配不出才退回跑马灯,藏着那层停着")
        }
        let notchFeed = app("UI/NotchPlayback.swift"), cardModifiers = app("UI/NotchCardModifiers.swift")
        expectEqual(sourceHas(notchFeed, "Publishers.CombineLatest3(p.$notchLyrics, shownCurrentLine, shown)\n .map { lyrics, current, secondary in\n NotchEarLyricLines.currentOnLeft(lyrics, secondary: secondary, showsCurrentLine: current != nil)\n }\n .gated(by: live, assign: \\.earLyricsCurrentOnLeft, on: self)")
                    && sourceHas(display, "NotchEarLyricLines.showsCurrentLine(left: left.earLyric, right: right.earLyric)")
                    && sourceHas(controller, "\"leftEarLyric\": earLines.left?.rawValue ?? NSNull(), \"rightEarLyric\": earLines.right?.rawValue ?? NSNull(),"),
                    true, "耳朵轮流(契约): 左右按灵动岛那一面的序号、跟主行同一拍更新,去重认「有耳朵在画当前句」,debug/state 报两耳各画哪句")
        expectEqual(sourceHas(topRowView, "let lines = NotchEarLyricLines.resolve(left: left, right: right, currentOnLeft: playback.earLyricsCurrentOnLeft)")
                    && sourceHas(topRowView, "if let line, let spec = earLyricRow(line, kind: kind, side: side) {\n earLyricRowView(spec)\n .modifier(NotchEarLyricFadeIn(fades: kind == .next && !reduceMotion))\n .id(spec.lineKey)")
                    && sourceHas(cardModifiers, ".opacity(fades && !shown ? 0 : 1)\n .onAppear {\n guard fades, !shown else { return }\n withAnimation(.easeOut(duration: Self.duration)) { shown = true }")
                    && !topRowView.contains("ZStack {\n singleLyricLine") && !cardModifiers.contains("NotchEarLyricTurn"),
                    true, "耳朵轮流(契约): 每只耳朵一个图层行、按句子认身份,轮到等着的那句时原地转正;新来的等待句淡入、走掉的当场消失")
        let earNotes = sourceBody("static func earLyricsNote(left: NotchEarModule, right: NotchEarModule) -> String?", in: display)
        expectEqual(sourceHas(settingsRows, "if current.earLyric != nil,\n let note = NotchEarModule.earLyricsNote(left: settings.notchLeftEar, right: settings.notchRightEar) {\n SettingsNote { Text(note) }\n }")
                    && sourceHas(earNotes, "if left == .lyrics, right == .lyrics { return L10n.t(\"左右耳轮流显示，唱到的那句染色\") }")
                    && sourceHas(earNotes, "let lines = NotchEarLyricLines.resolve(left: left.earLyric, right: right.earLyric, currentOnLeft: true)")
                    && sourceHas(earNotes, "case (.current?, .next?): return L10n.t(\"左耳显示当前句，右耳显示下一句\")")
                    && sourceHas(earNotes, "case (.current?, nil): return L10n.t(\"左耳显示当前句\")")
                    && sourceHas(earNotes, "case (nil, .next?): return L10n.t(\"右耳显示下一句\")")
                    && sourceHas(earNotes, "case (nil, nil): return nil")
                    && !display.contains("earLyricNote:"), true,
                    "耳朵轮流(契约): 「显示内容」下面和「歌词放在 · 耳朵」下面是同一句按两耳组合说的话,按各耳实际画哪一句说,不再每只耳朵各写一句")
        expectEqual(sourceHas(settings, "notchShowLyrics = (defaults.object(forKey: Keys.notchShowLyrics) as? Bool) ?? Self.defaultNotchShowLyrics")
                    && sourceHas(settings, "notchLyricsInTopRow = (defaults.object(forKey: Keys.notchLyricsInTopRow) as? Bool) ?? Self.defaultNotchLyricsInTopRow")
                    && !settings.contains("removeObject(forKey: Keys.notchShowLyrics)")
                    && sourceHas(settings, "static let defaultNotchLyricsInTopRow = false"), true,
                    "歌词三档(契约): 旧的「收起时显示歌词」原样读,新加的「放在顶行」默认关,升级上来的配置不改写")
        // 「歌词放在」四档(05 章决策 172、174):合成设置的读写、设置页按档露出哪几行、ⓘ 按档说、快捷面板同一个设置。
        let locationProperty = sourceBody("var notchLyricsLocation: NotchLyricsLocation {", in: settings)
        let lyricRows = sourceBody("struct NotchLyricRowSettingsRows: View", in: app("SettingsView.swift"))
        let quick = app("MenuBar/MenuBarPanelQuickSettings.swift")
        let placementWrite = locationProperty.range(of: "notchLyricsPlacement = placement")
        let earWrite = locationProperty.range(of: "notchLeftEar = change.ears.left")
        expectEqual([sourceHas(locationProperty, "get { NotchLyricsLocation(placement: notchLyricsPlacement, left: notchLeftEar.earLyric, right: notchRightEar.earLyric) }"),
                     sourceHas(locationProperty, "lyrics: .lyrics, fallback: NotchEarPair(left: Self.defaultNotchLeftEar, right: Self.defaultNotchRightEar),"),
                     placementWrite != nil && earWrite != nil && placementWrite!.lowerBound < earWrite!.lowerBound,
                     sourceHas(lyricRows, "SettingsTileGrid {\n NotchBehaviorToggleTile(item: .karaoke)\n if reach.anyLyricRow {"),
                     sourceHas(lyricRows, "if reach.steadyRow {\n NotchBehaviorToggleTile(item: .lyricRowFade)\n }"),
                     sourceHas(lyricRows, "SettingsRowGroup { VStack(spacing: 0) { secondaryRows(reach) } }\n if showsSize {\n SettingsRowGroup { VStack(spacing: 0) { sizeRows(reach) } }"),
                     sourceHas(lyricRows, "if reach.steadyRow {\n NotchLyricRowHeightRow()\n }"),
                     sourceHas(settingsRows, "trailingWrapsBelow: true\n ) {\n SettingsGlassTabPicker(selection: $settings.notchLyricsLocation,\n options: NotchLyricsLocation.allCases,"),
                     sourceHas(settingsRows, "help: location.help,"),
                     !settingsRows.contains("改放耳朵") && !settingsRows.contains("targetHasNotch"),
                     sourceHas(settingsRows, "settings.notchEarsBeforeEarLyrics = nil"),
                     sourceHas(sourceBody("func setNotchEarModule(_ module: NotchEarModule, left: Bool) {", in: settings),
                               "let remembered = NotchLyricsLocation.rememberedAfterEarEdit(")
                        && sourceHas(settingsRows, "settings.setNotchEarModule(module, left: side == .left)"),
                     sourceHas(quick, "PanelGlassMenuPicker(selection: $settings.notchLyricsLocation,\n options: NotchLyricsLocation.allCases, label: { $0.displayName })"),
                     sourceHas(quick, "let reach = settings.notchLyricLookReach\n alignmentRow(selection: $settings.notchLyricsAlignment,"),
                     !quick.contains("$settings.notchLyricsPlacement"),
                     sourceHas(stage, "case .ears: parts.append(L10n.t(\"歌词在两耳\"))"),
                     sourceHas(stage, "if reach.steadyRow, settings.notchFadeLyricRowOnHover {"),
                     sourceHas(debugLinks, "if let lyricsLocation { AppSettings.shared.notchLyricsLocation = lyricsLocation }"),
                     sourceHas(controller, "\"lyricsLocation\": AppSettings.shared.notchLyricsLocation.rawValue,")],
                    Array(repeating: true, count: 19),
                    "歌词放在(契约): 四档由三档和左右耳合成、先写三档再换耳朵;设置页只露出这一档用得到的行;ⓘ 只说选中那一档,刘海屏选中间不再提示放不下;恢复默认清记忆、耳朵浮层改模块时记住;快捷面板与摘要按同一档;调试深链与 debug/state")
        // 快捷操作「显示 / 隐藏歌词」(05 章决策 173):那颗键和调试深链走同一个 toggle,写入顺序不让歌词行冒出来一下,设置里选档清记忆。
        let toggleBody = sourceBody("func toggleNotchLyricsHidden() {", in: settings)
        let expandedView = app("UI/NotchLyricsView+Expanded.swift")
        let earsFirst = toggleBody.range(of: "if toEars { writeEars() }")
        let placementThen = toggleBody.range(of: "if next.placement != notchLyricsPlacement { notchLyricsPlacement = next.placement }")
        let earsLast = toggleBody.range(of: "if !toEars { writeEars() }")
        expectEqual([sourceHas(expandedView, "label: controller.lyricsLocationHidden ? L10n.t(\"显示歌词\") : L10n.t(\"隐藏歌词\"),\n dimmed: controller.lyricsLocationHidden) {\n AppSettings.shared.toggleNotchLyricsHidden()"),
                     !expandedView.contains("notchShowLyrics.toggle()"),
                     sourceHas(toggleBody, "let next = NotchLyricsLocation.toggledHidden("),
                     earsFirst != nil && placementThen != nil && earsLast != nil
                        && earsFirst!.lowerBound < placementThen!.lowerBound && placementThen!.lowerBound < earsLast!.lowerBound,
                     sourceHas(locationProperty, "if !NotchLyricsLocation.keepsHiddenMemory(from: notchLyricsLocation, to: newValue), notchLyricsBeforeHidden != nil {\n notchLyricsBeforeHidden = nil"),
                     sourceHas(settingsRows, "settings.notchEarsBeforeEarLyrics = nil\n settings.notchLyricsBeforeHidden = nil"),
                     sourceHas(settings, "NotchLyricsLocation(placement: notchLyricsPlacement, left: after.left.earLyric, right: after.right.earLyric) != .hidden {\n notchLyricsBeforeHidden = nil"),
                     sourceHas(debugLinks, "case .notchToggleLyrics:\n AppSettings.shared.toggleNotchLyricsHidden()"),
                     sourceHas(sourceBody("func setNotchLyricsPlacement(_ placement: NotchLyricsPlacement) {", in: settings),
                               "if !NotchLyricsLocation.keepsHiddenMemory(from: notchLyricsLocation, to: next), notchLyricsBeforeHidden != nil {\n notchLyricsBeforeHidden = nil")
                        && sourceHas(debugLinks, "if let placement { AppSettings.shared.setNotchLyricsPlacement(placement) }")
                        && sourceHas(debugLinks, "AppSettings.shared.setNotchLyricsPlacement(\n NotchLyricsPlacement(showsLyrics: showLyrics, inTopRow: AppSettings.shared.notchLyricsInTopRow))")
                        && !debugLinks.contains("AppSettings.shared.notchShowLyrics = showLyrics")
                        && !debugLinks.contains("AppSettings.shared.notchLyricsPlacement = placement"),
                     sourceHas(debugLinks, "\"notch\": AppSettings.shared.notchOverlayEnabled ? NotchLyricsWindowController.shared.debugState as Any : NSNull(),"),
                     sourceHas(controller, "let hidden = NotchLyricsLocation(placement: lyricsPlacement, left: leftEarModule.earLyric, right: rightEarModule.earLyric) == .hidden"),
                     sourceHas(controller, "self?.rightEarModule = module\n self?.recomputeGeometry(animate: false)\n self?.refreshLyricsLocationHidden()"),
                     sourceHas(controller, "\"lyricsBeforeHidden\": AppSettings.shared.notchLyricsBeforeHidden.map")],
                    Array(repeating: true, count: 13),
                    "隐藏歌词(契约): 快捷键与调试深链走同一个 toggle,结果是耳朵档先换耳朵再写三档、否则反过来;设置里选档、耳朵浮层改出歌词、调试深链改三档、恢复默认清记忆;键的文案按「不显示」;debug/state 报记忆,灵动岛关着时不建控制器")
    }

    // ---- NotchCardLayout:卡片宽高、各块画不画、收起判据(真窗口和编辑台读同一份,05 章决策 109)----
    //
    // 数字按 NotchExpandedMetrics 现行尺寸手算:展开区满配 = 三键 35 + 下一句 17 + 进度条 24 = 76;头部三行字 14+12+11+2、
    // 封面 32、快捷操作 22,上 12 下 14 两份间距;空闲面板 = 27 + 12 + 10 = 49。
    do {
        let m = L.Metrics(cardPadding: 10, contentInset: 16, collapsedEarWidth: 34,
                          milestonePanelHeight: 76, trackDropHeight: 26, progressLineStrip: 4)
        let base = L(metrics: m, isCollapsed: false, isExpanded: false, notchWidth: 180, contentTopInset: 32,
                     steadyCardWidth: 360, expandedCardWidth: 468, lyricRowHeight: 44, expandedLyricListHeight: 0,
                     hasTrack: true, isAdBreak: false, hasMilestone: false, hasTrackDrop: false, transientBannerActive: false,
                     showsProgressLine: false, progressLineStyle: .bottom, showsLyrics: true, trackHasLyricPreview: true,
                     trackHasScrubber: true,
                     expandedShowsNextLine: true, expandedShowsControls: true, trackInfoShowsArtwork: false,
                     trackInfoShowsTitle: false, trackInfoShowsArtist: false, trackInfoShowsAlbum: false,
                     expandedShowsQuickActions: false)
        func with(_ change: (inout L) -> Void) -> L { var l = base; change(&l); return l }
        let expanded = with { $0.isExpanded = true }
        expectEqual(base.cardHeight, 76, "卡片布局: 稳态 = 顶行 + 歌词行")
        expectEqual(base.cardWidth, 360, "卡片布局: 稳态宽")
        expectEqual(expanded.cardHeight, 152, "卡片布局: 展开 = 顶行 + 歌词行 + 展开区满配 76")
        expectEqual(expanded.cardWidth, 468, "卡片布局: 展开宽")
        let collapsed = with { $0.isCollapsed = true }
        expectEqual(collapsed.cardHeight, 32, "卡片布局: 收起只留顶行")
        expectEqual(collapsed.cardWidth, 268, "卡片布局: 收起宽 = 刘海 + 两只收起耳朵 + 两侧内边距")
        expectEqual(with { $0.isCollapsed = true; $0.steadyCardWidth = 250 }.cardWidth, 250, "卡片布局: 收起宽不比稳态宽")
        expectEqual(with { $0.isCollapsed = true; $0.notchWidth = 0 }.cardWidth, 268,
                    "卡片布局: 没有刘海的屏收起时中间按 180pt 留空,跟内建屏一样大,不缩成两只耳朵那 88pt")
        expectEqual(with { $0.notchWidth = 0 }.cardWidth, 360, "卡片布局: 没有刘海的屏稳态宽不变")
        expectEqual(with { $0.hasMilestone = true }.cardHeight, 108, "卡片布局: 报喜 = 顶行 + 报喜面板")
        expectEqual(with { $0.hasMilestone = true; $0.isCollapsed = true }.cardHeight, 32, "卡片布局: 收起优先于报喜")
        // 没有曲目:稳态只剩顶行,展开只长出空闲面板。
        let idle = with { $0.hasTrack = false }
        expectEqual(idle.cardHeight, 32, "卡片布局: 没曲目时稳态只剩顶行")
        expectEqual(idle.cardHeight(expanded: true), 81, "卡片布局: 没曲目时展开只长出空闲面板 49")
        expectEqual(with { $0.hasTrack = false; $0.idlePanelHeight = 62 }.cardHeight(expanded: true), 94,
                    "卡片布局: 空闲面板按承载方给的那一档高度长")
        expectEqual(idle.showsLyricRow || idle.showsExpandedTrackInfo, false, "卡片布局: 没曲目时歌词行、头部都不画")
        // 关着「显示歌词」:稳态退成状态栏,掉歌名 / 横幅 / 进度线各多长一截;展开照常留歌词行。
        let noLyrics = with { $0.showsLyrics = false }
        expectEqual(noLyrics.cardHeight, 32, "卡片布局: 关着歌词行时稳态只剩顶行")
        expectEqual(noLyrics.showsLyricRow, false, "卡片布局: 关着歌词行时稳态不画歌词行")
        expectEqual(with { $0.showsLyrics = false; $0.isExpanded = true }.showsLyricRow, true, "卡片布局: 关着歌词行时展开照常画当前行")
        expectEqual(with { $0.showsLyrics = false; $0.isExpanded = true }.cardHeight, 152, "卡片布局: 关着歌词行时展开照常留歌词行")
        expectEqual(with { $0.showsLyrics = false; $0.hasTrackDrop = true }.cardHeight, 58, "卡片布局: 关着歌词行时为掉出来的歌名多长 26")
        expectEqual(with { $0.showsLyrics = false; $0.transientBannerActive = true }.cardHeight, 58, "卡片布局: 关着歌词行时为横幅多长 26")
        expectEqual(with { $0.hasTrackDrop = true }.cardHeight, 76, "卡片布局: 开着歌词行时掉歌名盖在歌词行上,不另长")
        expectEqual(with { $0.showsLyrics = false; $0.showsProgressLine = true }.cardHeight, 36, "卡片布局: 关着歌词行时进度线多长 4")
        expectEqual(with { $0.showsLyrics = false; $0.showsProgressLine = true; $0.hasTrackDrop = true }.cardHeight, 62,
                    "卡片布局: 掉歌名和进度线两截叠加")
        expectEqual(with { $0.showsProgressLine = true }.cardHeight, 76, "卡片布局: 开着歌词行时进度线不另长")
        expectEqual(with { $0.showsLyrics = false; $0.showsProgressLine = true; $0.isExpanded = true }.cardHeight, 152,
                    "卡片布局: 展开时不为进度线多长(展开区有自己那条进度条)")
        // 横幅、进度线画不画。
        expectEqual(with { $0.showsLyrics = false; $0.transientBannerActive = true }.showsBannerStrip, true, "卡片布局: 关着歌词行时横幅画在多长的那截")
        expectEqual(with { $0.transientBannerActive = true }.showsBannerStrip, false, "卡片布局: 开着歌词行时横幅盖在歌词行上,不画那截")
        expectEqual(with { $0.showsLyrics = false; $0.transientBannerActive = true; $0.isExpanded = true }.showsBannerStrip, false,
                    "卡片布局: 展开时不画横幅那截")
        expectEqual(with { $0.showsLyrics = false; $0.transientBannerActive = true; $0.hasMilestone = true }.showsBannerStrip, false,
                    "卡片布局: 报喜时不画横幅那截")
        expectEqual(with { $0.showsProgressLine = true }.showsBottomProgressLine, true, "卡片布局: 稳态画底边进度线")
        // 描边投影:卡片伸出顶行超过阈值才画,展开总画;收起、关歌词行的 32pt、只多一截底边进度线的 36pt 不画。
        expectEqual([base.showsCardEdge, expanded.showsCardEdge, with { $0.lyricRowHeight = 26 }.showsCardEdge,
                     with { $0.showsLyrics = false; $0.hasTrackDrop = true }.showsCardEdge,
                     with { $0.showsLyrics = false; $0.transientBannerActive = true }.showsCardEdge,
                     with { $0.showsLyrics = false; $0.hasMilestone = true }.showsCardEdge,
                     with { $0.showsLyrics = false; $0.isExpanded = true }.showsCardEdge,
                     with { $0.hasTrack = false; $0.isExpanded = true }.showsCardEdge],
                    [true, true, true, true, true, true, true, true],
                    "卡片边缘: 挂歌词行(含最矮 26)、掉歌名、横幅、报喜、展开都画描边投影")
        expectEqual([collapsed.showsCardEdge, noLyrics.showsCardEdge, idle.showsCardEdge,
                     with { $0.showsLyrics = false; $0.showsProgressLine = true }.showsCardEdge,
                     with { $0.showsLyrics = false; $0.showsProgressLine = true; $0.progressLineStyle = .ears }.showsCardEdge,
                     with { $0.hasMilestone = true; $0.isCollapsed = true }.showsCardEdge],
                    [false, false, false, false, false, false],
                    "卡片边缘: 收起、关歌词行 32pt、没曲目、底边进度线 36pt、耳朵进度线不画描边投影")
        expectEqual(with { $0.notchWidth = 0; $0.contentTopInset = 24 }.showsCardEdge
                    && !with { $0.notchWidth = 0; $0.contentTopInset = 24; $0.showsLyrics = false; $0.showsProgressLine = true }.showsCardEdge,
                    true, "卡片边缘: 没有刘海的屏按菜单栏高度量伸出多少")
        // 顶行歌词(05 章决策 158):没有刘海的屏、选「顶行」,稳态 322 宽、两耳各 28,中间 246 给当前句;卡片就是菜单栏那么高。
        let topRow = with { $0.notchWidth = 0; $0.contentTopInset = 24; $0.showsLyrics = false
            $0.steadyCardWidth = 322; $0.topRowLyricsWidth = 246 }
        expectEqual([topRow.cardHeight, topRow.cardWidth, topRow.earWidth(cardWidth: 322), topRow.topRowGap], [24, 322, 28, 246],
                    "顶行歌词: 卡片高 = 菜单栏高、宽 = 稳态宽,耳朵收到 28,中间 246 给歌词")
        expectEqual([topRow.showsTopRowLyrics, topRow.showsCardEdge, topRow.showsLyricRow], [true, false, false],
                    "顶行歌词: 画顶行那句,不伸出菜单栏、不画描边投影,不画下面的歌词行")
        expectEqual([with { $0.topRowLyricsWidth = 246; $0.isExpanded = true }.showsTopRowLyrics,
                     with { $0.topRowLyricsWidth = 246; $0.isCollapsed = true }.showsTopRowLyrics,
                     with { $0.topRowLyricsWidth = 246; $0.hasMilestone = true }.showsTopRowLyrics,
                     with { $0.topRowLyricsWidth = 246; $0.hasTrack = false }.showsTopRowLyrics,
                     with { $0.topRowLyricsWidth = 0 }.showsTopRowLyrics],
                    [false, false, false, false, false], "顶行歌词: 展开、收起、报喜、没曲目、宽度 0 时不画")
        let topRowExpanded = with { $0.notchWidth = 0; $0.contentTopInset = 24; $0.showsLyrics = false
            $0.steadyCardWidth = 322; $0.topRowLyricsWidth = 246; $0.isExpanded = true }
        expectEqual([topRowExpanded.topRowGap, topRowExpanded.showsLyricRow ? 1 : 0], [0, 1],
                    "顶行歌词: 展开时中间不再留歌词那段,当前句回到下面那份歌词行")
        expectEqual(with { $0.notchWidth = 0; $0.contentTopInset = 24; $0.showsLyrics = false; $0.topRowLyricsWidth = 246
            $0.hasTrackDrop = true }.cardHeight, 50, "顶行歌词: 掉歌名照「不显示」那样临时多长 26")
        expectEqual(with { $0.showsProgressLine = true; $0.isExpanded = true }.showsBottomProgressLine, false, "卡片布局: 展开不画底边进度线")
        expectEqual(with { $0.showsProgressLine = true; $0.isCollapsed = true }.showsBottomProgressLine, false, "卡片布局: 收起不画底边进度线")
        // 「耳朵」那一档:卡片不为它变高;关着歌词行时掉歌名 / 横幅那一截伸出来就让开。
        func ears(_ change: (inout L) -> Void = { _ in }) -> L {
            with { $0.showsProgressLine = true; $0.progressLineStyle = .ears; change(&$0) }
        }
        expectEqual([ears().showsEarProgressLine, ears().showsBottomProgressLine], [true, false],
                    "进度线耳朵: 稳态画耳朵那根、不画底边那根")
        expectEqual(with { $0.progressLineStyle = .ears }.showsEarProgressLine, false, "进度线耳朵: 关着进度线不画")
        expectEqual(ears { $0.showsLyrics = false }.cardHeight, 32, "进度线耳朵: 关着歌词行时卡片不为它多长")
        expectEqual([ears { $0.showsLyrics = false; $0.hasTrackDrop = true }.showsEarProgressLine,
                     ears { $0.showsLyrics = false; $0.transientBannerActive = true }.showsEarProgressLine,
                     ears { $0.hasTrackDrop = true }.showsEarProgressLine], [false, false, true],
                    "进度线耳朵: 关着歌词行时掉歌名 / 横幅那截伸出来就让开,开着歌词行时不让")
        expectEqual([ears { $0.isExpanded = true }.showsEarProgressLine, ears { $0.isCollapsed = true }.showsEarProgressLine,
                     ears { $0.hasMilestone = true }.showsEarProgressLine, ears { $0.hasTrack = false }.showsEarProgressLine],
                    [false, false, false, false], "进度线耳朵: 展开、收起、报喜、没曲目时不画")
        // 卡片 360 宽,刘海 180 宽 32 高;肩膀 4、卡片底角 8,线心内缩 1(2pt 线贴着外沿)。
        let low = NotchEarProgressPath(width: 360, height: 32, notchWidth: 180, notchHeight: 32, shoulder: 4, cardCornerRadius: 8, inset: 1)
        expectEqual([low.startX, low.shoulderRadius, low.x, low.bottomY, low.cornerRadius, low.endX], [3, 5, 5, 31, 7, 90],
                    "进度线耳朵: 关着歌词行时从屏幕上沿顺着肩膀弯进侧边、贴着外沿走,停在刘海左沿")
        expectEqual(abs(low.length - (5 * asin(0.8) + 20 + .pi / 2 * 7 + 78)) < 1e-9, true,
                    "进度线耳朵: 半边长 = 肩膀弧 + 竖段 + 底角四分之一圆弧 + 底边段")
        let noShoulder = NotchEarProgressPath(width: 360, height: 24, notchWidth: 0, notchHeight: 24, shoulder: 0, cardCornerRadius: 6, inset: 1)
        expectEqual([noShoulder.startX, noShoulder.shoulderRadius, noShoulder.shoulderSweep], [1, 0, 0],
                    "进度线耳朵: 没有肩膀时从竖段顶端直接起笔")
        expectEqual(NotchEarProgressPath(width: 360, height: 76, notchWidth: 180, notchHeight: 32, shoulder: 4, cardCornerRadius: 19,
                      inset: 1.75).endX, 180, "进度线耳朵: 开着歌词行时底边露在刘海下面,走到正中")
        expectEqual([32, 38, 44, 60].map {
            NotchEarProgressPath(width: 360, height: $0, notchWidth: 180, notchHeight: 32, shoulder: 4, cardCornerRadius: 8, inset: 1).endX
        }, [90, 135, 180, 180], "进度线耳朵: 卡片变形时底边露出刘海的头 12pt 里终点从刘海边平滑挪到正中,不跳")
        expectEqual(NotchEarProgressPath(width: 360, height: 24, notchWidth: 0, notchHeight: 24, shoulder: 3, cardCornerRadius: 6,
                      inset: 1.75).endX, 180, "进度线耳朵: 无刘海屏走到正中")
        expectEqual(NotchEarProgressPath(width: 360, height: 32, notchWidth: 180, notchHeight: 32, shoulder: 4, cardCornerRadius: 1,
                      inset: 1.75).cornerRadius, 0, "进度线耳朵: 卡片底角比内缩还小时直角拐弯")
        expectEqual(NotchEarProgressPath(width: 196, height: 32, notchWidth: 180, notchHeight: 32, shoulder: 4, cardCornerRadius: 8,
                      inset: 1.75).endX, 12, "进度线耳朵: 耳朵窄到刘海左沿在圆弧里时终点停在圆弧末端,不倒退")
        // 卡片外形和沿外沿的线自己把圆弧拆成折线:每段弦的拱高不超过 0.005pt,正负扫角一样,退化情形 1 段。
        let arcCases: [(CGFloat, CGFloat)] = [(4, .pi / 2), (14.5, .pi / 2), (30, -.pi / 2), (0.5, .pi / 2), (60, .pi)]
        expectEqual(arcCases.allSatisfy { r, sweep in
            let n = ArcFlattening.segments(radius: r, sweep: sweep)
            let sagitta = r * (1 - cos(abs(sweep) / CGFloat(n) / 2))
            return sagitta <= ArcFlattening.maxDeviation + 1e-9 && n >= 2
                && (n == 2 || r * (1 - cos(abs(sweep) / CGFloat(n - 1) / 2)) > ArcFlattening.maxDeviation)
        }, true, "外形圆弧拆折线: 段数刚好够把拱高压在 0.005pt 以内,不多拆")
        expectEqual([ArcFlattening.segments(radius: 0, sweep: 1), ArcFlattening.segments(radius: 10, sweep: 0),
                     ArcFlattening.segments(radius: 1e6, sweep: 2 * .pi)], [1, 1, ArcFlattening.maxSegments],
                    "外形圆弧拆折线: 半径或扫角为 0 时 1 段,封顶 maxSegments")
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let playing = ProgressAnchor(durationMs: 200_000, progressMs: 30_000, rate: 1, progressTs: nil, baseAgeMs: 0, fetchedAt: t0)
        let seeked = ProgressAnchor(durationMs: 200_000, progressMs: 90_000, rate: 1, progressTs: nil, baseAgeMs: 0,
                                    fetchedAt: t0.addingTimeInterval(5))
        let reanchored = ProgressAnchor(durationMs: 200_000, progressMs: 35_000, rate: 1, progressTs: nil, baseAgeMs: 0,
                                        fetchedAt: t0.addingTimeInterval(5))
        let frozen = ProgressAnchor(durationMs: 200_000, progressMs: 35_000, rate: 0, progressTs: nil, baseAgeMs: 0,
                                    fetchedAt: t0.addingTimeInterval(5), isFrozen: true)
        let startKey = Motion.jumpKey(anchor: playing, now: t0.addingTimeInterval(0.2))
        expectEqual([Motion.jumpKey(anchor: playing, now: t0.addingTimeInterval(7.2)) == startKey,
                     Motion.jumpKey(anchor: reanchored, now: t0.addingTimeInterval(5.2)) == startKey,
                     Motion.jumpKey(anchor: seeked, now: t0.addingTimeInterval(5.2)) != startKey,
                     Motion.jumpKey(anchor: frozen, now: t0.addingTimeInterval(5.2)) == nil,
                     Motion.jumpKey(anchor: nil, now: t0) == nil], [true, true, true, true, true],
                    "进度线耳朵: 正常往前走、重新对表时判据不变(不补间),跳了进度会变(滑过去),暂停为 nil")
        expectEqual([NotchProgressLineChoice(shows: false, style: .ears), NotchProgressLineChoice(shows: true, style: .bottom), NotchProgressLineChoice(shows: true, style: .ears)],
                    [.off, .bottom, .ears], "进度线: 开关关着就是不显示,开着按样式分底边 / 耳朵")
        expectEqual(NotchProgressLineChoice.allCases.map(\.shows), [false, true, true], "进度线: 选底边 / 耳朵时打开开关")
        expectEqual(NotchProgressLineChoice.allCases.map(\.style), [nil, .bottom, .ears], "进度线: 选不显示时样式留着上一次的")
        // 多行歌词:展开时歌词那一格换成列表,不画下一句预览;广告时退回一行歌词。
        let list = with { $0.isExpanded = true; $0.expandedLyricListHeight = 120 }
        expectEqual(list.showsExpandedLyricList, true, "卡片布局: 开着多行歌词时展开换成列表")
        expectEqual(list.showsExpandedLyricPreview, false, "卡片布局: 开着多行歌词时不画下一句预览")
        expectEqual(list.cardHeight, 211, "卡片布局: 列表 120 + 三键 35 + 进度条 24")
        expectEqual(with { $0.expandedLyricListHeight = 120 }.cardHeight, 76, "卡片布局: 列表只在展开时占高度")
        expectEqual(with { $0.isExpanded = true; $0.expandedLyricListHeight = 120; $0.isAdBreak = true }.cardHeight, 135,
                    "卡片布局: 广告时不换列表,也不画下一句")
        expectEqual(with { $0.isExpanded = true; $0.expandedLyricListHeight = 120; $0.trackHasLyricPreview = false }.showsExpandedLyricList,
                    false, "卡片布局: 这首没歌词时不换列表")
        expectEqual(with { $0.isExpanded = true; $0.trackHasLyricPreview = false; $0.trackHasScrubber = false }.cardHeight, 111,
                    "卡片布局: 没下一句、没时长的歌展开区只剩三键")
        // 展开头部:按开关现算,广告期间只剩快捷操作。
        let header = with { $0.isExpanded = true; $0.trackInfoShowsArtwork = true; $0.trackInfoShowsTitle = true; $0.trackInfoShowsArtist = true }
        expectEqual(header.expandedTrackInfoHeight, 32, "卡片布局: 头部高 = max(封面 32, 两行字 27)")
        expectEqual(header.expandedTrackInfoHeaderHeight, 58, "卡片布局: 头部总高 = 内容 + 上 12 下 14")
        expectEqual(header.cardHeight, 210, "卡片布局: 展开区满配 76 + 头部 58")
        let adHeader = with { $0.isExpanded = true; $0.trackInfoShowsTitle = true; $0.isAdBreak = true }
        expectEqual(adHeader.showsExpandedTrackInfo, false, "卡片布局: 广告期间四项曲目字段不画,头部整块不画")
        expectEqual(with { $0.isExpanded = true; $0.trackInfoShowsTitle = true; $0.isAdBreak = true; $0.expandedShowsQuickActions = true }
                        .expandedTrackInfoHeaderHeight, 48, "卡片布局: 广告期间头部只剩快捷操作那排 22")
        // 展开区上限:按设置留,不看这首有没有下一句、有没有时长,不看广告。
        var largeHeader = header
        largeHeader.textMetrics = NotchTextMetrics(fontSize: 32, mainHeight: 38, secondaryHeight: 24)
        largeHeader.inlineHeader = true
        let added = largeHeader.inlineHeaderExtraHeight
        expectEqual(added, 0, "放大歌词不会撑高封面旁的歌名和歌手")
        expectEqual(largeHeader.expandedTrackInfoHeaderHeight, added, "合并顶行仅为超出原高度的部分留位")
        let expandedHeight = largeHeader.cardHeight
        largeHeader.inlineHeader = false
        expectEqual(largeHeader.expandedTrackInfoHeight, 32, "歌名歌手独立一行时不超过封面高度")
        expectEqual(largeHeader.cardHeight - expandedHeight, largeHeader.expandedTrackInfoHeaderHeight - added,
                    "合并与分行两种状态的歌词起点和整卡高度同步变化")
        largeHeader.isExpanded = false
        largeHeader.showsLyrics = false
        largeHeader.hasTrackDrop = true
        expectEqual(largeHeader.trackDropHeight, 46, "歌词隐藏时，换歌提示仍能放下 32pt 字和字影")
        expectEqual(base.expandedExtraHeightMax, 76, "卡片布局: 展开区上限满配 76")
        expectEqual(with { $0.trackHasLyricPreview = false; $0.trackHasScrubber = false }.expandedExtraHeightMax, 76,
                    "卡片布局: 展开区上限不看曲目级数据")
        expectEqual(with { $0.expandedShowsNextLine = false }.expandedExtraHeightMax, 59, "卡片布局: 关掉下一句预览省 17")
        expectEqual(with { $0.expandedLyricListHeight = 120 }.expandedExtraHeightMax, 59, "卡片布局: 开着多行歌词不留下一句那截")
        expectEqual(with { $0.trackInfoShowsArtwork = true; $0.isAdBreak = true }.expandedExtraHeightMax, 134,
                    "卡片布局: 展开区上限不看广告态")
        // 顶行内边距与耳宽。
        expectEqual(base.topRowPadding, 10, "卡片布局: 稳态顶行内边距 10")
        expectEqual(expanded.topRowPadding, 16, "卡片布局: 展开宽够时顶行收到内容那一列的 16")
        expectEqual(base.earWidth(cardWidth: 360), 80, "卡片布局: 耳宽 = (卡宽 − 刘海 − 2×内边距) / 2")
        expectEqual(expanded.earWidth(cardWidth: 468), 128, "卡片布局: 展开耳宽按展开内边距算")
        expectEqual(base.earWidth(cardWidth: 150), 0, "卡片布局: 卡片比刘海窄时耳宽夹到 0")
        // 收起判据。
        func collapse(paused: Bool = true, collapses: Bool = true, hide: Bool = false, fromCollapsed: Bool = false,
                      adCollapses: Bool = false, ad: Bool = false, expanded: Bool = false) -> Bool {
            L.isCollapsed(collapsesWhenPaused: collapses, isPlaying: !paused, hideWhenNotPlaying: hide,
                          vanishesFromCollapsed: fromCollapsed, collapsesDuringAds: adCollapses, isAdBreak: ad, isExpanded: expanded)
        }
        expectEqual(collapse(), true, "收起判据: 开着「暂停时收起」暂停就收")
        expectEqual(collapse(paused: false), false, "收起判据: 在播不收")
        expectEqual(collapse(collapses: false), false, "收起判据: 关着「暂停时收起」暂停也不收")
        expectEqual(collapse(hide: true), false, "收起判据: 开着「暂停时隐藏」时暂停直接缩进刘海,不经过收起态")
        expectEqual(collapse(hide: true, fromCollapsed: true), true, "收起判据: 从收起的样子缩进去的那一次照旧算收起")
        expectEqual(collapse(paused: false, collapses: false, adCollapses: true, ad: true), true, "收起判据: 广告看「广告时收起」")
        expectEqual(collapse(paused: false, collapses: true, adCollapses: false, ad: true), false, "收起判据: 「暂停时收起」不连广告一起收")
        expectEqual(collapse(expanded: true), false, "收起判据: 展开时一律不算收起")
    }
    do {
        let chrome = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI/NotchChromeSource.swift"), encoding: .utf8)) ?? ""
        let wiring = sourceBody("var cardLayout: NotchCardLayout {", in: chrome)
        let pairs = ["metrics: NotchMetrics.cardLayout", "isCollapsed: isCollapsed", "isExpanded: isExpanded", "notchWidth: notchWidth",
                     "contentTopInset: contentTopInset", "steadyCardWidth: steadyCardWidth", "expandedCardWidth: expandedCardWidth",
                     "lyricRowHeight: lyricRowHeight", "expandedLyricListHeight: expandedLyricListHeight", "hasTrack: hasTrack",
                     "isAdBreak: isAdBreakNow", "hasMilestone: milestone != nil", "hasTrackDrop: trackDrop != nil",
                     "transientBannerActive: transientBannerActive", "showsProgressLine: showsProgressLine", "showsLyrics: showsLyrics",
                     "trackHasLyricPreview: expandedShowsLyricPreview", "trackHasScrubber: expandedShowsScrubber",
                     "expandedShowsNextLine: expandedShowsNextLine", "expandedShowsControls: showsBottomControls", "centeredControls: centeredControls",
                     "trackInfoShowsArtwork: expandedTrackInfoShowsArtwork", "trackInfoShowsTitle: expandedTrackInfoShowsTitle",
                     "trackInfoShowsArtist: expandedTrackInfoShowsArtist", "trackInfoShowsAlbum: expandedTrackInfoShowsAlbum",
                     "expandedShowsQuickActions: expandedShowsQuickActions", "idlePanelHeight: idlePanelHeight"]
        expectEqual(pairs.filter { !wiring.contains($0) }, [], "卡片布局接线: 承载方每一项状态填进 NotchCardLayout 对应的参数(05 章决策 109)")
    }

    // ---- NotchWidthBounds / NotchWidthRangeDrag:稳态宽 / 展开宽这一对的不变量 ----
    //
    // 「配置宽度的时候可以设置一个上限和一个下限,下限就是正常状态的宽度,上限就是悬浮展开
    // 时候的宽度」。唯一的不变量是**展开 ≥ 稳态**;这组断言守的是它在读侧(真窗口 / 编辑台)、
    // 写侧(三个入口落盘前的归一)、以及编辑台双滑块的两条交互规则上都成立。
    do {
        expectEqual(B.expandedWidth(steady: 360, expandedSetting: 460), 460,
                    "宽度对: 展开设定比稳态宽就用展开设定")
        expectEqual(B.expandedWidth(steady: 420, expandedSetting: 360), 420,
                    "宽度对: 老用户稳态调到过 420、展开还是默认 360 → hover 不变窄也不多长")
        expectEqual(B.expandedWidth(steady: 360, expandedSetting: 360), 360,
                    "宽度对: 两值相等 = 展开不加宽(升级前的观感)")
        // 展开态顶行收到下面那一列内容的边界(16pt),左耳左沿、右耳右沿跟歌词 / 进度条对齐;展开宽不够时只收多出来的一半,耳朵不比稳态窄。
        expectEqual(B.topRowPadding(expanded: false, steadyWidth: 256, expandedWidth: 468, cardPadding: 10, contentInset: 16), 10,
                    "顶行边距: 稳态 / 收起照旧 10pt")
        expectEqual(B.topRowPadding(expanded: true, steadyWidth: 256, expandedWidth: 468, cardPadding: 10, contentInset: 16), 16,
                    "顶行边距: 展开宽够时收到内容那一列的 16pt")
        expectEqual(B.topRowPadding(expanded: true, steadyWidth: 360, expandedWidth: 366, cardPadding: 10, contentInset: 16), 13,
                    "顶行边距: 展开只宽 6pt 时两侧各收 3pt,耳宽跟稳态一样")
        expectEqual(B.topRowPadding(expanded: true, steadyWidth: 360, expandedWidth: 360, cardPadding: 10, contentInset: 16), 10,
                    "顶行边距: 两值相等时展开跟稳态一样")
        // 滑杆能拖的区间:下界抬到耳朵下限、向上取整到步长,不越过上界(05 章决策 104)。
        expectEqual(B.usableRange(earFloor: 340.9), 342 ... 800, "宽度区间: 耳朵下限 340.9 向上取整到 342,不量化到下限以下")
        expectEqual(B.usableRange(earFloor: 252), 252 ... 800, "宽度区间: 下限正好是步长倍数时原样")
        expectEqual(B.usableRange(earFloor: 900), 798 ... 800, "宽度区间: 下限越过上界时留一个步长,不给零长区间")
        expectEqual(B.usableExpandedRange(steadyWidth: 361), 362 ... 800, "宽度区间: 展开滑杆下界 = 稳态真实宽向上取整")
        expectEqual(B.usableExpandedRange(steadyWidth: 120), 200 ... 800, "宽度区间: 展开滑杆下界不低于存储层下界")
        expectEqual(B.usableExpandedRange(steadyWidth: 800), 798 ... 800, "宽度区间: 稳态拉满时展开留一个步长")
        expectEqual(B.storageRange.lowerBound.truncatingRemainder(dividingBy: B.step) == 0
                    && B.storageRange.upperBound.truncatingRemainder(dividingBy: B.step) == 0, true,
                    "宽度区间: 存储层两端是步长的整数倍(snap 先夹后量化)")
        expectEqual(B.normalized(steady: 400, expanded: 360) == (400, 400), true,
                    "宽度对: 稳态拖过展开,落盘前把展开顶上去")
        expectEqual(B.normalized(steady: 300, expanded: 360) == (300, 360), true,
                    "宽度对: 稳态往下调不碰展开")
        expectEqual(B.normalized(steady: 360, expanded: 300) == (360, 360), true,
                    "宽度对: 展开拖到稳态以下停在稳态")

        expectEqual(D.thumb(pressX: 40, steadyX: 30, expandedX: 120, dx: 0), .steady,
                    "双滑块: 按下点离哪只近就认领哪只(左)")
        expectEqual(D.thumb(pressX: 110, steadyX: 30, expandedX: 120, dx: -5), .expanded,
                    "双滑块: 离右边近就认领右边,位移方向不参与")
        expectEqual(D.thumb(pressX: 80, steadyX: 80, expandedX: 80, dx: 0), nil,
                    "双滑块: 两只重叠且还没动 → 先不认领")
        expectEqual(D.thumb(pressX: 80, steadyX: 80, expandedX: 80, dx: 3), .expanded,
                    "双滑块: 两只重叠往右拖走的是上限")
        expectEqual(D.thumb(pressX: 80, steadyX: 80, expandedX: 80, dx: -3), .steady,
                    "双滑块: 两只重叠往左拖走的是下限")
        expectEqual(D.dragging(.steady, to: 300, steady: 360, expanded: 460) == (300, 460), true,
                    "双滑块: 拖下限,上限不动")
        expectEqual(D.dragging(.steady, to: 480, steady: 360, expanded: 460) == (460, 460), true,
                    "双滑块: 下限拖过上限被挡住,不把上限推走")
        expectEqual(D.dragging(.expanded, to: 500, steady: 360, expanded: 460) == (360, 500), true,
                    "双滑块: 拖上限,下限不动")
        expectEqual(D.dragging(.expanded, to: 340, steady: 360, expanded: 460) == (360, 360), true,
                    "双滑块: 上限拖过下限被挡住,不把下限推走")
    }

    // ---- 歌词行「副行」四选一----
    //
    // 两条不变量:① rawValue 直接落 UserDefaults,四个值和顺序改了就是改存量配置;② 两行叠起来必须塞进
    // 44pt 的行高 —— 一旦塞不下,卡片高度公式就得多一个入参,那正是方案二刻意绕开的整片雷区。
    // 展开区「下一句预览」的顶掉判据只有 Core 这一份,真窗口和设置页替身都调它(contracts 组守着调用点)。
    do {
        expectEqual(LyricSecondaryLine.allCases.map(\.rawValue), ["off", "nextLine", "translation", "romanization"],
                    "副行: 四个 rawValue 与声明顺序是存量配置的一部分,别动")
        expectEqual(LyricSecondaryLine.off.showsSecondaryRow, false, "副行: 不显示 → 歌词行回到单行排法")
        expectEqual(LyricSecondaryLine.allCases.filter(\.showsSecondaryRow).count, 3, "副行: 其余三档都画副行")
        expectEqual(LyricSecondaryLine.allCases.filter(\.hidesExpandedNextLinePreview), [.nextLine],
                    "副行: 只有「下一句」会顶掉展开区的下一句预览(译文 / 罗马音里没有下一句,不该顶)")
        for secondary in LyricSecondaryLine.allCases {
            expectEqual(LyricSecondaryLine.expandedNextLinePreviewVisible(userToggle: false, secondary: secondary), false,
                        "副行: 用户关了展开区预览,任何副行选项下都不画(\(secondary.rawValue))")
            expectEqual(LyricSecondaryLine.expandedNextLinePreviewVisible(userToggle: true, secondary: secondary),
                        secondary != .nextLine,
                        "副行: 用户开着展开区预览,只有「下一句」把它顶掉(\(secondary.rawValue))")
        }
        // 整首没有译文 / 读音时(「无译文时 / 无读音时」):换成下一句时展开区那行「下一句」留空不重复,只显示歌词时
        // 主行回到提前亮出的那一句、副行没字;有一句带译文就照旧。
        func row(_ text: String, translation: String? = nil) -> SyncedLyricLine {
            SyncedLyricLine(romanization: nil, translation: translation, mainText: text, words: nil, wordGroups: nil, side: nil)
        }
        let plain = [row("故事的小黄花"), row("从出生那年就飘着")]
        let viaNext = LyricSecondaryLine.translation.resolved(in: plain, fallback: .nextLine)
        let viaMain = LyricSecondaryLine.translation.resolved(in: plain, fallback: .mainOnly)
        expectEqual([viaNext.expandedPreviewText(next: "B", afterCompact: "C"),
                     viaMain.expandedPreviewText(next: "B", afterCompact: "C")], [nil, "C"],
                    "副行回退: 换成下一句时展开区预览留空,只显示歌词时接提前亮出的那一句往后数")
        expectEqual([viaNext.secondaryText(currentLine: plain[0], nextLineText: "从出生那年就飘着"),
                     viaMain.secondaryText(currentLine: plain[0], nextLineText: "从出生那年就飘着")],
                    ["从出生那年就飘着", nil], "副行回退: 副行换成下一句,或没有字")
        expectEqual([viaNext.displayedLine(compactLine: plain[1], currentLine: plain[0])?.plainText,
                     viaMain.displayedLine(compactLine: plain[1], currentLine: plain[0])?.plainText],
                    ["故事的小黄花", "从出生那年就飘着"], "副行回退: 只显示歌词时主行按单行取句(提前亮出下一句)")
        let withTranslation = LyricSecondaryLine.translation.resolved(in: plain + [row("晴天", translation: "Sunny")], fallback: .mainOnly)
        expectEqual([withTranslation.expandedPreviewText(next: "B", afterCompact: "C"),
                     withTranslation.secondaryText(currentLine: plain[0], nextLineText: "B")], ["B", nil],
                    "副行回退: 有一句带译文就照旧(没译文的句子副行空着、展开区照常预览下一句)")
        expectEqual(LyricSecondaryLine.allCases.map { $0.expandedPreviewText(next: "B", afterCompact: "C") }, ["C", nil, "B", "B"],
                    "副行回退: 展开区预览只在副行就是下一句时留空")
        expectEqual(R.mainFontSizeRange, 11...32, "字体: 主行支持逐级调到 32pt")
        expectEqual(R.contentMinimumRowHeight(fontSize: 32, twoLines: true), 76, "高度: 32pt 双行保留上下边距")
        let offsets = NotchEarInsets()
        expectEqual([offsets.artwork, offsets.equalizer], [8, 8], "封面音浪默认各内收 8pt")
        let custom = NotchEarInsets(artwork: 26, equalizer: 3)
        expectEqual(custom.placement(hasArtwork: true, hasEqualizer: false, room: 32).outer, 26, "封面独立调整")
        expectEqual(custom.placement(hasArtwork: false, hasEqualizer: true, room: 32).outer, 3, "音浪独立调整")
        expectEqual(custom.placement(hasArtwork: true, hasEqualizer: true, room: 32).gap, 23, "同侧不叠加内移")
        expectEqual(custom.placement(hasArtwork: true, hasEqualizer: false, room: -4).outer, 0, "过窄时不挤压内容")
        expectEqual([Double.nan, -1, 48, 13.6].map(NotchEarInsets.clamped), [8, 0, 32, 14], "内移量落在可调范围")
        let singleFit = NotchTopRowLyrics.fit(steadyWidth: 420, earWidth: 44, cardPadding: 10, notchWidth: 0, iconInset: 8)
        expectEqual([singleFit.cardWidth, singleFit.lyricWidth], [420, 296], "内移后保持岛宽和歌词中心")
        let tightFit = NotchTopRowLyrics.fit(steadyWidth: 128, earWidth: 44, cardPadding: 10, notchWidth: 0, iconInset: 32)
        expectEqual(tightFit.lyricWidth, NotchTopRowLyrics.minimumLyricWidth, "窄岛优先保留歌词最小宽度")
        let buttons = NotchQuickSlots.default
        expectEqual(buttons.inlineActions(centeredControls: true), [.toggleLyrics, .lastfm, .settings, .close],
                    "合并顶行隐藏搜索和重复的收藏")
        expectEqual(buttons.inlineActions(centeredControls: false), [.favorite, .toggleLyrics, .lastfm, .settings, .close],
                    "无居中控制时顶行保留收藏")
        let customButtons = buttons.placing(.searchLyrics, row: 1, slot: 0)
        expectEqual(customButtons.inlineActions(centeredControls: true).last, .searchLyrics, "手动添加的搜索仍可用")
        let bothOff = buttons.setting(.close, visible: false).setting(.toggleLyrics, visible: false)
        expectEqual(bothOff.setting(.toggleLyrics, visible: true).setting(.close, visible: true), buttons,
                    "两颗快捷键独立开关，不交换原来的位置")
        for action in [NotchQuickAction.toggleLyrics, .close] {
            let off = buttons.setting(action, visible: false)
            expectEqual(off.inlineActions(centeredControls: true).contains(action), false, "能隐藏顶行按钮")
            expectEqual(off.setting(action, visible: true), buttons, "打开按钮后格子复原")
        }
        for width: CGFloat in [350, 500, 530] {
            expectEqual(NotchIslandSizing.fitsInlineHeader(width: width, height: 44, centered: true, padding: 16,
                                                           artworkInset: 8, waveWidth: 29, actionsWidth: 96),
                        width >= 500, "500pt 和 530pt 能合并，窄岛回退到分行布局")
        }
        expectEqual(NotchIslandSizing.fitsInlineHeader(width: 500, height: 44, centered: true, padding: 16,
                                                       artworkInset: 8, waveWidth: 29, actionsWidth: 168),
                    false, "自定义快捷键过多时回退到分行布局")
        func island(_ height: Double, notch: CGFloat = 0, topLyrics: Bool = false) -> NotchIslandSizing {
            NotchIslandSizing(screenTop: notch > 0 ? 38 : 24, notchWidth: notch, wantsControls: true,
                              topRowLyrics: topLyrics, earLyrics: false, fontSize: 32, belowHeight: topLyrics ? 0 : R.contentMinimumRowHeight(fontSize: 32, twoLines: true),
                              requestedHeight: height)
        }
        expectEqual(island(0).heightRange, 112...148, "高度: 按钮和歌词决定常态总高度范围")
        expectEqual(island(126).topRowHeight, 50, "高度: 自定义总高扣除真实歌词高度")
        expectEqual(island(.nan).height, 112, "高度: 无效设置采用自适应下限")
        expectEqual(island(300).height, 148, "高度: 超过上限时夹回")
        expectEqual(island(0, notch: 178).centeredControls, false, "高度: 切回有刘海屏自动避让")
        expectEqual(island(0, notch: 178).topRowHeight, 38, "高度: 不小于物理刘海")
        expectEqual(island(0, topLyrics: true).topRowHeight, 46, "高度: 顶行歌词自动放大")
        expectEqual(island(0, topLyrics: true).centeredControls, false, "顶行歌词和居中控制互斥")
        expectEqual(R.rowHeight, 80, "副行: 大字号下歌词行仍有调高空间")
        expectEqual(R.twoLineStackHeight, 31, "副行: 15 + 3 + 13 = 31")
        expectEqual(R.twoLineStackHeight <= R.rowHeight, true,
                    "副行: 两行叠起来必须塞进行高,否则卡片高度公式要多一个入参")
        expectEqual((R.rowHeight - R.twoLineStackHeight) / 2 >= 4, true, "副行: 上下各留至少 4pt,别贴边")

        // 「字体」组:主行字号可调、行高随内容变化。范围上限必须让两行 + 间距仍塞进去且上下各留 ≥ 4pt ——
        // 这条不变量比"17 这个数"更重要,改范围先过这里;默认字号下三个度量逐个等于改动前的硬编码(升级不变样)。
        expectEqual(R.mainLineHeight(fontSize: R.defaultMainFontSize), 15, "字体: 默认 13pt 的主行高度仍是 15")
        expectEqual(R.mainLineHeight, 15, "字体: 不带字号的默认主行高度也是 15")
        expectEqual(R.secondaryLineHeight, 13, "字体: 副行 11pt 高度仍是 13")
        expectEqual([17, 24, 32].map { R.secondaryFontSize(forMain: $0) }, [11, 15, 20], "字体: 原字号不变，大字档同步放大副行")
        expectEqual(R.mainFontSizeRange.contains(R.defaultMainFontSize), true, "字体: 默认字号落在合法区间内")
        expectEqual(R.mainFontSizeRange.lowerBound < R.defaultMainFontSize, true, "字体: 区间要能往小调")
        let maxStack = R.twoLineStackHeight(fontSize: R.mainFontSizeRange.upperBound)
        expectEqual(maxStack <= R.rowHeight, true, "字体: 最大字号下两行仍塞进歌词行(\(maxStack))")
        expectEqual((R.rowHeight - maxStack) / 2 >= 4, true, "字体: 最大字号下上下仍各留 ≥ 4pt(\(maxStack))")
        expectEqual(R.clampedMainFontSize(99), R.mainFontSizeRange.upperBound, "字体: 越界字号夹回上限")
        expectEqual(R.clampedMainFontSize(1), R.mainFontSizeRange.lowerBound, "字体: 越界字号夹回下限")
        expectEqual(R.mainLineHeight(fontSize: 99), R.mainLineHeight(fontSize: R.mainFontSizeRange.upperBound),
                    "字体: 行高按夹回后的字号算,越界配置不把行撑破")
        expectEqual(R.lineHeight(fontSize: 16.6), 19, "字体: 行高先把字号取整再 +2")
        expectEqual(OverlayFontWeight.semibold.lighter(by: OverlayFontWeight.notchSecondarySteps), .medium,
                    "字体: 默认档 semibold 推出的副行粗细 = 改动前硬编码的 medium")

        // 「高度」:上限 80,默认刚好放得下文字;实际高度夹到装得下当前字号和副行为止(上下各留 4pt、不低于换歌歌名条那 26pt)。
        expectEqual(R.contentMinimumRowHeight(fontSize: 13, twoLines: false), 26,
                    "高度: 默认字号单行 15 + 8 = 23,不低于歌名条那 26")
        expectEqual(R.contentMinimumRowHeight(fontSize: 13, twoLines: true), 39, "高度: 默认字号两行 31 + 8 = 39")
        expectEqual(R.contentMinimumRowHeight(fontSize: 17, twoLines: false), 27, "高度: 17pt单行 19 + 8 = 27")
        expectEqual(R.contentMinimumRowHeight(fontSize: 17, twoLines: true), 43, "高度: 17pt两行 35 + 8 = 43")
        for size in Int(R.mainFontSizeRange.lowerBound)...Int(R.mainFontSizeRange.upperBound) {
            for twoLines in [false, true] {
                let floor = R.contentMinimumRowHeight(fontSize: CGFloat(size), twoLines: twoLines)
                expectEqual(floor < R.rowHeight, true,
                            "高度: 任何合法字号下滑杆都还有得调(\(size)pt,两行 \(twoLines),下限 \(floor))")
            }
        }
        expectEqual(R.effectiveRowHeight(setting: R.minimumRowHeight, fontSize: 13, twoLines: true), 39,
                    "高度: 默认设定(存成最矮)开着副行刚好放得下两行")
        expectEqual(R.effectiveRowHeight(setting: R.minimumRowHeight, fontSize: 13, twoLines: false), 26,
                    "高度: 默认设定关着副行刚好放得下一行")
        expectEqual(R.effectiveRowHeight(setting: R.minimumRowHeight, fontSize: 17, twoLines: true), 43,
                    "高度: 默认设定跟着字号变高")
        expectEqual(R.effectiveRowHeight(setting: 44, fontSize: 13, twoLines: true), 44, "高度: 保留原来的 44")
        expectEqual(R.effectiveRowHeight(setting: 30, fontSize: 13, twoLines: false), 30, "高度: 单行调到 30 就画 30")
        expectEqual(R.effectiveRowHeight(setting: 30, fontSize: 13, twoLines: true), 39,
                    "高度: 设得比两行要的矮时撑回 39,不裁字")
        expectEqual(R.effectiveRowHeight(setting: 10, fontSize: 13, twoLines: false), 26, "高度: 越界的小值夹回下限")
        expectEqual(R.effectiveRowHeight(setting: 99, fontSize: 13, twoLines: false), R.rowHeight, "高度: 越界的大值夹回上限")
        expectEqual(R.effectiveRowHeight(setting: 30.4, fontSize: 13, twoLines: false), 30, "高度: 按整 pt 画")
        expectEqual(R.effectiveRowHeight(setting: 30, fontSize: 99, twoLines: true),
                    R.contentMinimumRowHeight(fontSize: 32, twoLines: true), "高度: 越界字号先夹回再算下限")
        // 滑杆写回:拖到最底存成「刚好放得下」,之后关掉副行会跟着矮回一行;拖到别处存原值。
        expectEqual(R.storedRowHeight(fromSlider: 39, fontSize: 13, twoLines: true), R.minimumRowHeight,
                    "高度: 两行时拖到最底存成跟随最小值,不存 39")
        expectEqual(R.effectiveRowHeight(setting: R.storedRowHeight(fromSlider: 39, fontSize: 13, twoLines: true),
                                         fontSize: 13, twoLines: false), 26,
                    "高度: 拖到最底以后关掉副行,矮回一行的高度")
        expectEqual(R.storedRowHeight(fromSlider: 40, fontSize: 13, twoLines: true), 40, "高度: 不在最底存原值")
        expectEqual(R.storedRowHeight(fromSlider: 26, fontSize: 13, twoLines: false), R.minimumRowHeight,
                    "高度: 单行拖到最底同样存成跟随最小值")
        expectEqual(R.storedRowHeight(fromSlider: 30.4, fontSize: 13, twoLines: false), 30, "高度: 存整 pt")
    }

    // 「高度」的接线:真窗口订阅三项设置、窗口高度用实际行高;卡片高度读 chrome 的实际行高;编辑台舞台按上限留高度;
    // 不再有固定 44 的行高常量(拿它排版会在用户调过高度后跟卡片对不上)。
    do {
        let ui = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        func read(_ name: String) -> String {
            (try? String(contentsOfFile: ui.appendingPathComponent(name).path, encoding: .utf8)) ?? ""
        }
        let controller = read("NotchLyricsWindowController.swift")
        let view = notchCardSource(read)
        let stage = notchStageSource(read)
        expectEqual(sourceHas(sourceBody("private func feedSimulatedHover(", in: controller),
                              "simulatedHoverPointer = inside ? NSPoint(x: frame.midX + offset.x, y: frame.maxY - offset.y) : nil"),
                    true, "模拟悬停(契约): 模拟点出了卡片就放掉,停在卡片外不发 off=1 时之后的真指针悬停照常")
        let scrubber = sourceBody("private func scrubberAndTimes(", in: view)
        let bar = read("ProgressFillLayer.swift")
        expectEqual(sourceHas(scrubber, "ProgressFillLayer(color: playedColor, trackColor: trackColor,")
                    && bar.contains("ProgressFillGeometry.leadingOffset(") && bar.contains("layer?.masksToBounds = true")
                    && bar.contains("layer?.backgroundColor = trackColor?.cgColor")
                    && bar.contains("override func hitTest(_ point: NSPoint) -> NSView? { nil }")
                    && !scrubber.contains("Canvas {") && !scrubber.contains("drawingGroup")
                    && !scrubber.contains(".frame(width:") && !scrubber.contains(".clipShape(Capsule())"), true,
                    "展开区进度条: 底轨和已播段在同一棵图层树里,不用逐拍重画的 Canvas,进度不改布局宽度、不靠 offset 加胶囊裁,不挡拖动")
        expectEqual(controller.contains(
            "AppSettings.shared.$notchLyricRowHeight, AppSettings.shared.$notchFontSize, AppSettings.shared.$notchSecondaryLine")
                    && controller.contains("height: max(geo.notchHeight + max(lyricRowHeight, expandedLyricListHeight) + expandedExtraHeightMax,"), true,
                    "高度接线: 真窗口订阅行高、字号、副行三项,窗口高度用实际行高")
        expectEqual(view.contains("var lyricRowHeight: CGFloat { get }")
                    && view.contains("lyricRowHeight: lyricRowHeight,"), true,
                    "高度接线: chrome 给实际行高,卡片高度公式读它")
        expectEqual(stage.contains("var lyricRowHeight: CGFloat { settings.notchEffectiveLyricRowHeight }")
                    && sourceHas(stage, "chrome.contentTopInset + max(NotchLyricRowMetrics.rowHeight, chrome.expandedLyricListHeight)\n + chrome.expandedExtraHeightMax"),
                    true, "高度接线: 编辑台替身现读实际行高,舞台按上限留高度(拖滑杆时整页不跳)")
        for (name, source) in [("NotchLyricsView", view), ("NotchEditorStage", stage), ("NotchLyricsWindowController", controller)] {
            expectEqual(source.isEmpty, false, "高度接线: 读到 \(name).swift")
            expectEqual(source.contains("compactRowHeight"), false, "高度接线: \(name) 里不再有固定行高常量 compactRowHeight")
        }
        // 默认刚好放得下文字;两根滑杆都经同一个写回(拖到最底存成跟随最小值)。
        let app = ui.deletingLastPathComponent()
        func readApp(_ rel: String) -> String {
            (try? String(contentsOfFile: app.appendingPathComponent(rel).path, encoding: .utf8)) ?? ""
        }
        expectEqual(readApp("Settings/AppSettings.swift")
                        .contains("static let defaultNotchLyricRowHeight = Double(NotchLyricRowMetrics.minimumRowHeight)"), true,
                    "高度接线: 默认值存成最矮,实际高度刚好放得下文字")
        for rel in ["SettingsView.swift", "MenuBar/MenuBarPanelQuickSettings.swift"] {
            expectEqual(readApp(rel).contains("settings.setNotchLyricRowHeight(fromSlider:"), true,
                        "高度接线: \(rel) 的「高度」滑杆经 setNotchLyricRowHeight(fromSlider:) 写回")
        }
    }

    // ---- 灵动岛 hover 命中判定----
    //
    // 现象是「鼠标只是移到灵动岛下面就展开了」。真机探针实测:`.contentShape(Rectangle)`
    // 只管住了横向,纵向的命中区仍是整扇窗(卡片 77pt 高,hover 进入事件的 y 给到 177),
    // 于是卡片下方那片透明区(压在用户自己的窗口上)也能把它捅开。判据因此改成自己拿
    // 坐标比,理由与那四条实测记录在 `NotchHoverHit` 头注里。
    do {
        let steady = (w: CGFloat(257), h: CGFloat(77))   // 实测的稳态卡片
        expectEqual(H.isInside(point: CGPoint(x: 127, y: 40), cardWidth: steady.w, cardHeight: steady.h),
                    true, "灵动岛命中: 卡片正中算在里面")
        expectEqual(H.isInside(point: CGPoint(x: 127, y: 76), cardWidth: steady.w, cardHeight: steady.h),
                    true, "灵动岛命中: 贴着下沿(76 < 77)仍算在里面")
        // 这四个点就是修复前把卡片捅开的那四条实测记录 —— 修复后必须全部判在外面。
        for p in [CGPoint(x: 11, y: 140), CGPoint(x: 177, y: 145),
                  CGPoint(x: 120, y: 176), CGPoint(x: 124, y: 177)] {
            expectEqual(H.isInside(point: p, cardWidth: steady.w, cardHeight: steady.h),
                        false, "灵动岛命中: 卡片下方透明区(\(Int(p.x)),\(Int(p.y)))不算在里面")
        }
        expectEqual(H.isInside(point: CGPoint(x: 300, y: 40), cardWidth: steady.w, cardHeight: steady.h),
                    false, "灵动岛命中: 卡片右侧之外不算")
        expectEqual(H.isInside(point: CGPoint(x: -1, y: 40), cardWidth: steady.w, cardHeight: steady.h),
                    false, "灵动岛命中: 负坐标不算")
        // 展开态卡片长到整扇窗那么大,同样那几个点这时就该算在里面(否则一展开就抖回去)。
        for p in [CGPoint(x: 120, y: 176), CGPoint(x: 124, y: 177)] {
            expectEqual(H.isInside(point: p, cardWidth: 482, cardHeight: 191),
                        true, "灵动岛命中: 展开后同一个点算在里面(展开卡片包含稳态卡片)")
        }

        // 稳态顶行以下那一截只显示、不接指针:顶行(刘海、两只耳朵)照旧展开,歌词行穿透;展开态整张卡都接指针。
        let top = CGFloat(32)
        expectEqual(H.region(point: CGPoint(x: 127, y: 20), cardWidth: steady.w, cardHeight: steady.h, passThroughBelow: top),
                    .card, "灵动岛命中: 顶行接指针")
        expectEqual(H.region(point: CGPoint(x: 127, y: 32), cardWidth: steady.w, cardHeight: steady.h, passThroughBelow: top),
                    .card, "灵动岛命中: 顶行下沿那条线算顶行")
        expectEqual(H.region(point: CGPoint(x: 127, y: 50), cardWidth: steady.w, cardHeight: steady.h, passThroughBelow: top),
                    .passThrough, "灵动岛命中: 歌词行只显示")
        expectEqual(H.region(point: CGPoint(x: 127, y: 140), cardWidth: steady.w, cardHeight: steady.h, passThroughBelow: top),
                    .outside, "灵动岛命中: 卡片下方透明区不算")
        expectEqual(H.region(point: CGPoint(x: 127, y: 50), cardWidth: steady.w, cardHeight: steady.h, passThroughBelow: nil),
                    .card, "灵动岛命中: 不给上沿时整张卡都接指针")
        expectEqual(H.region(point: CGPoint(x: 120, y: 150), cardWidth: 482, cardHeight: 191, passThroughBelow: nil),
                    .card, "灵动岛命中: 展开态往下够三键、进度条")

        // 指针进不了刘海那一块:刘海正下方那一条算顶行,收起的卡片(底边就是刘海下沿)从下往上也够得着;横着被系统挪过刘海算往里推。
        let notch = H.Notch(width: 185, bottom: 32)
        let collapsed = (w: CGFloat(256), h: CGFloat(32))
        expectEqual(H.region(point: CGPoint(x: 128, y: 33), cardWidth: collapsed.w, cardHeight: collapsed.h, passThroughBelow: nil, notch: notch),
                    .card, "灵动岛命中: 收起的卡片,刘海正下方那一条算顶行")
        expectEqual(H.region(point: CGPoint(x: 128, y: 33), cardWidth: collapsed.w, cardHeight: collapsed.h, passThroughBelow: nil),
                    .outside, "灵动岛命中: 不给刘海时照旧不算")
        expectEqual(H.region(point: CGPoint(x: 128, y: 32 + H.notchCatchDepth + 1), cardWidth: collapsed.w, cardHeight: collapsed.h,
                             passThroughBelow: nil, notch: notch), .outside, "灵动岛命中: 那一条只有 notchCatchDepth 深")
        expectEqual(H.region(point: CGPoint(x: 20, y: 33), cardWidth: collapsed.w, cardHeight: collapsed.h, passThroughBelow: nil, notch: notch),
                    .outside, "灵动岛命中: 耳朵正下方不算(指针够得着耳朵)")
        expectEqual(H.region(point: CGPoint(x: 128, y: 35), cardWidth: steady.w, cardHeight: steady.h, passThroughBelow: top, notch: notch),
                    .card, "灵动岛命中: 开着悬停淡化,刘海正下方那一条也算顶行")
        expectEqual(H.region(point: CGPoint(x: 20, y: 35), cardWidth: steady.w, cardHeight: steady.h, passThroughBelow: top, notch: notch),
                    .passThrough, "灵动岛命中: 歌词行其余部分照旧只显示")
        expectEqual([H.crossesNotch(from: CGPoint(x: 230, y: 20), to: CGPoint(x: 30, y: 20), cardWidth: collapsed.w, notch: notch),
                     H.crossesNotch(from: CGPoint(x: 30, y: 20), to: CGPoint(x: 225, y: 21), cardWidth: collapsed.w, notch: notch),
                     H.crossesNotch(from: CGPoint(x: 230, y: 20), to: CGPoint(x: 225, y: 20), cardWidth: collapsed.w, notch: notch),
                     H.crossesNotch(from: CGPoint(x: 230, y: 40), to: CGPoint(x: 30, y: 40), cardWidth: collapsed.w, notch: notch),
                     H.crossesNotch(from: CGPoint(x: 230, y: 20), to: CGPoint(x: 30, y: 20), cardWidth: collapsed.w, notch: H.Notch(width: 0, bottom: 32))],
                    [true, true, false, false, false], "灵动岛命中: 顶行里从刘海一侧到另一侧算被挪过刘海;同侧、顶行以下、没刘海都不算")
        // 过刘海展开后接着往同一边走出收起卡片的外沿:横扫路过(05 章决策 141)。展开卡 482 宽、收起卡 256 宽,同一个中心。
        expectEqual([H.sweptPastSteadyCard(rightward: true, x: 241 + 128 + 9, cardWidth: 482, steadyWidth: 256),
                     H.sweptPastSteadyCard(rightward: true, x: 241 + 128 + 7, cardWidth: 482, steadyWidth: 256),
                     H.sweptPastSteadyCard(rightward: false, x: 241 - 128 - 9, cardWidth: 482, steadyWidth: 256),
                     H.sweptPastSteadyCard(rightward: true, x: 241 - 128 - 9, cardWidth: 482, steadyWidth: 256)],
                    [true, false, true, false], "灵动岛命中: 往过刘海那一边走出收起卡片外沿 8pt 才算横扫路过,反方向不算")
        let root = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI/NotchWindowRoot.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(root, "passThroughBelow: controller.passThroughBandTop, notch: notch)")
                    && sourceHas(root, "NotchHoverHit.crossesNotch(from: last, to: point, cardWidth: cardWidth, notch: notch) {\ncontroller.expandFromNotchCrossing()"), true,
                    "灵动岛命中接线: 悬停按刘海那一条判,被挪过刘海时马上展开")
        let controllerSrc = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI/NotchLyricsWindowController.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(root, "steadyWidth: controller.steadyCardWidth,\noffset: controller.cardOffset) {\nnotchCrossing = nil\ncontroller.collapseAfterSweep()")
                    && sourceHas(controllerSrc, "let expanded = ((cardHovered && !hoverSuppressedUntilLeave) || editorialHovered) && !touch.isActive")
                    && sourceHas(sourceBody("private var cardHovered = false", in: controllerSrc), "if !cardHovered { hoverSuppressedUntilLeave = false }"), true,
                    "灵动岛命中接线: 过刘海展开后横扫走出去就收回,指针离开卡片前不再因悬停展开")
        expectEqual(sourceHas(root, ".overlay(alignment: .top) { notchCatchStrip }")
                    && sourceHas(root, "if let notch = controller.hoverNotch, !controller.isExpanded, controller.isSurfaceVisible, !controller.isVanished,\ncardHeight <= notch.bottom + 0.5 {")
                    && sourceHas(root, ".frame(width: notch.width, height: NotchHoverHit.notchCatchDepth)\n.contentShape(Rectangle())"), true,
                    "灵动岛命中接线: 卡片收起、底边就是刘海下沿时,刘海正下方单独放一块接收区(卡片矩形外 SwiftUI 不给悬停),展开后撤掉")

        // 「悬浮淡化」淡到的值跟悬浮歌词同一档。
        expectEqual(NotchPassThroughFade.opacity, 0.15, "灵动岛悬浮淡化: 淡到 15%,同悬浮歌词")
    }

    // ---- 广告态:「跳过广告」+ 头部让位----
    //
    // 用户圈出广告期间的展开卡「太呆了」,拍板「选用可以跳过广告的方案」。落地三件事:① 广告期间展开头部
    // 整块不画(状态与倒计时由歌词行接管);② 歌词行右端一颗「跳过广告」,去点 YT Music 页面自己的跳过按钮;
    // ③ 时间行不画歌词校准控件。下面钉的是 JS 契约(同 YouTubeMusicAdProbe 那套的规矩)和几条源码契约。
    do {
        let skipJS = YouTubeMusicAdSkipper.skipJS
        for js in [skipJS, YouTubeMusicAdSkipper.verifyJS] {
            expectEqual(js.contains("\""), false, "跳过广告 JS: 不含双引号(要嵌进 AppleScript 的双引号字符串)")
            expectEqual(js.contains("\\"), false, "跳过广告 JS: 不含反斜杠(AppleScript 会先当转义吃掉)")
        }
        for marker in ["ad-showing", "'SKIPPABLE|'", "'NOTYET|'", "'NOTFOUND'", ".ytp-ad-skip-button-modern", ".ytp-skip-ad-button",
                       "getBoundingClientRect", "/[0-9]+/", ".ytp-ad-simple-ad-badge"] {
            expectEqual(skipJS.contains(marker), true, "跳过广告 JS: 含 \(marker)")
        }
        for marker in ["ad-showing", "'STILL|'", "'CLEAR'", "'NOTFOUND'", ".ytp-ad-simple-ad-badge"] {
            expectEqual(YouTubeMusicAdSkipper.verifyJS.contains(marker), true, "跳过广告复核 JS: 含 \(marker)")
        }
        // 门槛脚本必须**只读**:不派事件、不点、不 seek(前五版试过的路,DOM 事件 YouTube 不认、seek 会让广告从头重放)。
        for forbidden in ["click()", "dispatchEvent", "currentTime =", "onAdUxClicked"] {
            expectEqual(skipJS.contains(forbidden), false, "跳过广告门槛 JS: 只读,不含 \(forbidden)")
        }
        expectEqual(YouTubeMusicAdSkipper.verifyJS.contains("currentTime ="), false, "跳过广告复核 JS: 只读,不给 video.currentTime 赋值")
        // AX 侧按 DOM class 认键,前缀要跟门槛脚本的选择器同源
        for prefix in AccessibilitySkipPress.skipButtonClassPrefixes {
            expectEqual(skipJS.contains("." + prefix), true, "跳过广告: AX class 前缀 \(prefix) 在门槛脚本的选择器里")
        }
        expectEqual(AccessibilitySkipPress.matchesSkipClass(["ytp-ad-skip-button-modern", "ytp-button", "ytp-ad-skip-button-icon-delhi"]), true,
                    "AX 认键: 真机抓到的那颗按钮的 class 命中")
        expectEqual(AccessibilitySkipPress.matchesSkipClass(["ytp-skip-ad-button"]), true, "AX 认键: 新版命名命中")
        expectEqual(AccessibilitySkipPress.matchesSkipClass(["ytp-ad-skip-button"]), true, "AX 认键: 旧版命名命中")
        do {
            func run(_ results: [pid_t: AccessibilitySkipPress.Outcome]) -> [String] {
                var asked: [String] = []
                let outcome = AccessibilitySkipPress.firstPress(results.keys.sorted()) { asked.append(String($0)); return results[$0]! }
                return asked + ["\(outcome)"]
            }
            expectEqual(run([1: .webAreaNotFound, 2: .pressed(desc: "skip"), 3: .pressed(desc: "other")]), ["1", "2", "\(AccessibilitySkipPress.Outcome.pressed(desc: "skip"))"],
                        "AX 按键 两份浏览器: 第一份里没有那一页,看下一份,按到就停")
            expectEqual(run([1: .buttonNotFound, 2: .webAreaNotFound]), ["1", "2", "buttonNotFound"], "AX 按键 两份浏览器: 都没按到,报走得最远的那个")
            expectEqual([run([1: .notTrusted, 2: .pressed(desc: "skip")]), run([:])], [["1", "notTrusted"], ["browserNotRunning"]],
                        "AX 按键 两份浏览器: 没权限不往下试;一份都没有算没在跑")
        }
        expectEqual(AccessibilitySkipPress.matchesSkipIdentifier("skip-button:7"), true, "AX 认键: Firefox 按 DOM id 命中")
        expectEqual(AccessibilitySkipPress.matchesSkipIdentifier("button"), false, "AX 认键: 别的 id 不算")
        for wrapper in [["ytp-ad-skip-button-slot"], ["ytp-ad-skip-button-container", "ytp-ad-skip-button-container-detached"],
                        ["ytp-ad-text", "ytp-ad-skip-button-text"], ["ytp-skip-ad-button__text"], ["style-scope", "yt-icon-button"], []] {
            expectEqual(AccessibilitySkipPress.matchesSkipClass(wrapper), false, "AX 认键: 包裹 / 子元素 / 无关 class 不命中 \(wrapper)")
        }
        expectEqual(AccessibilitySkipPress.matchesSkipTitle("跳过"), true, "AX 认键(标题兜底): 跳过")
        expectEqual(AccessibilitySkipPress.matchesSkipTitle(" Skip "), true, "AX 认键(标题兜底): Skip 带空白")
        expectEqual(AccessibilitySkipPress.matchesSkipTitle("跳过广告设置"), false, "AX 认键(标题兜底): 只认整词")

        // 「不可跳过的广告不画那颗键」(「如果当前广告不支持跳过的话就不要显示那个
        // 跳过的按钮」)。门槛脚本的三种返回 → 该不该画,是纯映射,钉在这里。
        expectEqual(YouTubeMusicAdSkipper.skippability(from: .skippable(desc: "BUTTON.ytp-ad-skip-button-modern", badge: "赞助商广告 1/2 ·", videoTime: 6)),
                    .ready, "跳过键门槛: 键有尺寸 = 现在就能跳")
        expectEqual(YouTubeMusicAdSkipper.skippability(from: .notYet(seconds: 5)), .after(seconds: 5), "跳过键门槛: 读到倒计时 = 可跳,还没到点")
        // 这一条是**核心判据**:页面那句「N 秒后可跳过」是可跳过广告独有的,
        // 读不到不是"读失败"、是"这条广告没有跳过这回事"。
        expectEqual(YouTubeMusicAdSkipper.skippability(from: .notYet(seconds: nil)), .never, "跳过键门槛: 没键也没倒计时 = 这条广告不给跳")
        expectEqual(YouTubeMusicAdSkipper.skippability(from: .notFound), .notInAd, "跳过键门槛: 没有标签页在放广告")

        expectEqual(YouTubeMusicAdSkipper.showsSkipButton(.ready), true, "画不画: 能跳才画")
        expectEqual(YouTubeMusicAdSkipper.showsSkipButton(.after(seconds: 3)), false, "画不画: 倒计时期间不画(按了也只会得到一句「还不能跳过」)")
        expectEqual(YouTubeMusicAdSkipper.showsSkipButton(.never), false, "画不画: 不可跳过的广告不画 —— 这次改动要的就是这一条")
        expectEqual(YouTubeMusicAdSkipper.showsSkipButton(.notInAd), false, "画不画: 广告已经结束就不画")
        expectEqual(YouTubeMusicAdSkipper.showsSkipButton(nil), false, "画不画: 门槛脚本没跑成时不画 —— 没确认能跳就不给键")
        expectEqual(YouTubeMusicAdSkipper.gateRetryDelay(after: nil, round: 0), YouTubeMusicAdSkipper.fastStartDelay, "门槛节奏: 脚本没跑成也继续探(开头快探)")
        expectEqual(YouTubeMusicAdSkipper.gateRetryDelay(after: nil), YouTubeMusicAdProbe.adRefreshInterval, "门槛节奏: 脚本没跑成之后按心跳重试,不放弃")

        expectEqual(YouTubeMusicAdSkipper.gateRetryDelay(after: .after(seconds: 5)), 5.4, "门槛节奏: 倒计时那一档等到点再问(多给 0.4s 渲染)")
        expectEqual(YouTubeMusicAdSkipper.gateRetryDelay(after: .after(seconds: 0)), 1.4, "门槛节奏: 秒数为 0 也至少等 1s,不打转")
        expectEqual(YouTubeMusicAdSkipper.gateRetryDelay(after: .after(seconds: 999)), 20.4, "门槛节奏: 离谱秒数被 20s 封顶")
        expectEqual(YouTubeMusicAdSkipper.gateRetryDelay(after: .ready), YouTubeMusicAdProbe.adRefreshInterval, "门槛节奏: 已经能跳也继续心跳(一次插播可能连放两条)")
        expectEqual(YouTubeMusicAdSkipper.gateRetryDelay(after: .never), YouTubeMusicAdProbe.adRefreshInterval,
                    "门槛节奏: 问出「不给跳」也继续心跳 —— 下一条可能就给跳")
        // 广告开头那几拍的 `never` 是"页面还没渲染出来",不是"这条不给跳"(真机时间线:
        // t+0.2 never → 按 5s 心跳等 → t+8.4 才 ready,而页面第 5 秒就放出了键)。
        expectEqual(YouTubeMusicAdSkipper.gateRetryDelay(after: .never, round: 0), YouTubeMusicAdSkipper.fastStartDelay, "门槛节奏: 开头第一拍的「不给跳」快探")
        expectEqual(YouTubeMusicAdSkipper.gateRetryDelay(after: .never, round: YouTubeMusicAdSkipper.fastStartRounds - 1), YouTubeMusicAdSkipper.fastStartDelay,
                    "门槛节奏: 快探窗口内都按快节奏")
        expectEqual(YouTubeMusicAdSkipper.gateRetryDelay(after: .never, round: YouTubeMusicAdSkipper.fastStartRounds), YouTubeMusicAdProbe.adRefreshInterval,
                    "门槛节奏: 出了快探窗口,「不给跳」才当真、退回心跳")

        // 灵动岛审计那一批的几处接线(契约)。
        do {
            let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("lyrimuse/UI")
            func src(_ name: String) -> String {
                (try? String(contentsOf: ui.appendingPathComponent(name), encoding: .utf8)) ?? ""
            }
            let controller = src("NotchLyricsWindowController.swift")
            let stage = notchStageSource(src)
            let view = notchCardSource(src)
            expectEqual(src("NotchLyricsWindow.swift").contains("becomesKeyOnlyIfNeeded = true"), true,
                        "灵动岛接线: 点按钮不抢键盘焦点")
            expectEqual(sourceHas(controller, "AppSettings.shared.$notchHideWhenNotPlaying, AppSettings.shared.$notchHideDuringScreenCapture,\n            AppSettings.shared.$notchContentWidth, AppSettings.shared.$notchExpandedContentWidth\n        )\n        .dropFirst()\n        .sink { [weak self] hide, captureHidden, width, expandedWidth in")
                        && sourceHas(controller, "if pinnedScreenID == nil {\n            AppSettings.shared.$notchScreenID")
                        && sourceHas(controller, ".receive(on: DispatchQueue.main)\n                .sink { [weak self] _ in self?.applyScreenSetting() }"), true,
                        "灵动岛接线: 自动隐藏两个开关、一对宽度由每个实例自己订阅(取 sink 参数),主实例另订屏幕(下一拍再读设置)")
            expectEqual(controller.contains("assignHideWhenNotPlaying(hide)")
                        && sourceHas(controller, "baseContentWidth = contentWidth\n baseExpandedContentWidth = expandedContentWidth\n recomputeGeometry(animate: false)"), true,
                        "灵动岛接线: 自动隐藏 / 宽度变了按 sink 收到的新值写镜像,不回读 AppSettings")
            let geometryBody = sourceBody("private func recomputeGeometry(animate: Bool) {", in: controller)
            expectEqual(!geometryBody.isEmpty && !geometryBody.contains("AppSettings.shared")
                        && sourceHas(controller, "self?.leftEarModule = module\n self?.recomputeGeometry(animate: false)")
                        && sourceHas(controller, "self?.rightEarModule = module\n self?.recomputeGeometry(animate: false)"), true,
                        "灵动岛接线: 几何重算只读镜像、没有覆盖参数,各条订阅先写镜像再重算(05 章决策 107)")
            expectEqual(!controller.contains("window?.sharingType != ")
                        && controller.contains("window?.sharingType = captureHidden ? .none : .readWrite"), true,
                        "灵动岛接线: 截屏时隐藏直接写 sharingType、不判等(运行中读回来的值不可靠,判等会跳过改成 .none)")
            let autoHide = src("AutoHideSettingsRows.swift"), mirrorSrc = src("NotchMirrorManager.swift")
            expectEqual(!stage.contains("NotchLyricsWindowController.shared.") && !autoHide.contains("NotchLyricsWindowController.shared.")
                        && !mirrorSrc.contains("settings.$notchHideWhenNotPlaying"), true,
                        "灵动岛接线: 恢复默认、宽度、屏幕、自动隐藏这些写入口只写设置,不再手动同步主实例;镜像管理器不另订一份")
            expectEqual(sourceHas(mirrorSrc, ".combineLatest(settings.$notchOverlayEnabled)\n .receive(on: DispatchQueue.main)\n .sink { allScreens, notchEnabled in"), true,
                        "灵动岛接线: 全部屏幕的副本下一拍再算,不在 willSet 里读到旧的屏幕设置")
            expectEqual(sourceHas(controller, "guard pinnedScreenID != nil else {\n setVisible(false)\n return\n }\n NotchLyricsWindowController.shared.setVisible(false)"), true,
                        "灵动岛接线: 副本上的 ✕ 转给主实例关,主实例和副本一起收掉")
            expectEqual(sourceHas(view, "LayerMarquee(id: playback.displayLine?.plainText ?? \"\",\n edgeFadeWidth: NotchMetrics.lyricEdgeFadeWidth,\n restingAlignment: restingAlignment,\n loops: false,\n isActive: surfaceVisible) {\n lyricContent(layerActive: layerActive)\n .font(playback.mainFont)"), true,
                        "灵动岛接线: 没有逐字时间的歌词行走图层跑马灯、滚到句尾就停,按窗口可见性停,字体在里面再写一次(05 章决策 99)")
            expectEqual(sourceHas(view, "return LayerMarquee(id: text, restingAlignment: alignment, isActive: surfaceVisible) {"), true,
                        "灵动岛接线: 耳朵里的歌名 / 歌手走图层跑马灯、按窗口可见性停(05 章决策 99)")
            expectEqual(sourceHas(view, ".environment(\\.marqueePaused, !playback.isPlayingNow)"), true,
                        "灵动岛接线: 暂停 / 停播时耳朵和歌词行的图层跑马灯原地冻住(不再无限循环提交帧)")
            expectEqual(sourceBytes(view, contain: "MarqueeText("), false,
                        "灵动岛接线: 灵动岛里不再有 SwiftUI 跑马灯 —— 逐帧 SwiftUI 动画每帧带整窗布局、提交(05 章决策 99)")
            expectEqual(sourceHas(view, "fallback()\n .modifier(NotchCardLayerActive(active: transients.banner == nil))")
                        && !sourceHas(view, "NotchTransientRow(banner: banner, tint: tint, inset: inset)\n .transition(.opacity)\n } else {"), true,
                        "灵动岛接线: 横幅盖上来时歌词行常驻、只藏起来,不拆掉重建(05 章决策 101)")
            expectEqual(sourceHas(view, "if controller.hasTrack {\n cardBodyLayer\n")
                        && sourceHas(view, ".modifier(NotchCardLayerActive(active: !controller.isCollapsed))"), true,
                        "灵动岛接线: 收起时顶行以下那一块常驻、只藏起来,收起态里悬停展开时照样错开淡入(05 章决策 101)")
            expectEqual(sourceHas(src("NotchWindowRoot.swift"), "reportsLineLayout: controller.reportsLineLayoutWidth")
                        && sourceHas(controller, "var reportsLineLayoutWidth: Bool { pinnedScreenID == nil }")
                        && !src("NotchWindowRoot.swift").contains("=== NotchLyricsWindowController.shared"), true,
                        "灵动岛接线: 「按宽度断句」的宽度只让主实例报,副本不覆盖;别在视图里跟 .shared 比身份,那是 .shared 自己 init 里的递归初始化、启动即崩(05 章决策 102)")
            expectEqual(sourceHas(controller, "if shrinking, inPlace, window.isVisible"), true,
                        "灵动岛接线: 只有原地变窄才晚半秒缩窗,换屏、挪位置当场到位(05 章决策 102)")
            expectEqual(sourceHas(src("NotchWindowRoot.swift"), ".animation(vanishAnimation) {\n $0.scaleEffect(controller.isVanished ? 0.001 : 1, anchor: vanishAnchor)")
                        && sourceHas(src("NotchWindowRoot.swift"), "guard offset != 0, cardWidth > 0 else { return .top }")
                        && !sourceBytes(src("NotchWindowRoot.swift"), contain: ".animation(vanishAnimation, value:"), true,
                        "灵动岛接线: 缩进刘海的缩放只套自己那条动画,回场跟卡片尺寸同一拍变时不被尺寸弹簧接管、不过冲(05 章决策 103)")
            expectEqual(sourceHas(src("NotchMilestonePanel.swift"), "DispatchQueue.main.asyncAfter(deadline: .now() + Self.startDelay) {\n if generation == round { fire(round: round) }"), true,
                        "灵动岛接线: 报喜碎屑等卡片长到报喜那一档再落,不悬在卡片外(05 章决策 103)")
            expectEqual(sourceBytes(view, contain: ".scale(scale: 0.94, anchor: .top)"), false,
                        "灵动岛接线: 顶行那块不带条件,挂 transition 永远不会播(05 章决策 103)")
            expectEqual(sourceBytes(view, contain: "func setExpanded(_ expanded: Bool)")
                        || sourceBytes(stage, contain: "func setExpanded(_ expanded: Bool)")
                        || sourceBytes(controller, contain: "func setExpanded(_ expanded: Bool)"), false,
                        "灵动岛接线: 协议里没人调用的 setExpanded(_:) 已删,别加回空实现(05 章决策 102)")
            // 订阅统一存进一个集合,teardown 一行清掉;不再单独开 AnyCancellable 字段(漏配一行清理就泄漏)。
            expectEqual(!controller.contains(": AnyCancellable?")
                        && sourceCount(controller, "\n        .store(in: &subscriptions)") >= 28
                        && controller.contains("subscriptions.removeAll()"), true,
                        "灵动岛接线: 订阅都存进 subscriptions,teardown 统一清掉")
            expectEqual(controller.contains("return ScreenIdentity.notched ?? NSScreen.screens.first"), true,
                        "灵动岛接线: 没有刘海时固定主屏,不跟着键盘焦点跳")
            expectEqual(controller.contains("var hideWhenNotPlaying: Bool = AppSettings.shared.notchHideWhenNotPlaying"), true,
                        "灵动岛接线: 暂停时隐藏的初值读设置,冷启动不闪")
            expectEqual(controller.components(separatedBy: "resetHoverAfterHide()").count - 1, 4,
                        "灵动岛接线: 两条收走窗口的路、窗口被挡住(锁屏 / 屏保 / 熄屏)都清悬停状态")
            expectEqual(view.contains("p.$currentLyricsOffsetMs")
                            && view.contains("timingEpoch: LyricsTimingEpoch.of(anchor: playback.anchor, pausedPositionMs: playback.pausedPositionMs,"), true,
                        "灵动岛接线: 订阅总偏移,偏移一变当前行重装")
            // 先算几何再建 hostingView:SwiftUI 第一次排版就拿终值,卡片不从占位窗口里那份旧版位置弹过去。见 05 章决策 64。
            let initBody = controller.components(separatedBy: "convenience init(pinnedScreenID: String?, presentsOnLockScreen: Bool = false) {").last ?? ""
            let geometryAt = initBody.range(of: "recomputeGeometry(animate: false)")?.lowerBound
            let hostingAt = initBody.range(of: "NSHostingView(rootView: NotchWindowRoot(controller: self))")?.lowerBound
            expectEqual(geometryAt != nil && hostingAt != nil && geometryAt! < hostingAt!, true,
                        "灵动岛接线: 初始化先算几何再建 hostingView")
            expectEqual(initBody.contains("hosting.frame = NSRect(origin: .zero, size: panel.frame.size)"), true,
                        "灵动岛接线: hostingView 按算好的窗口尺寸建,不按占位尺寸")
            // 展开区下一句那一行跟它留的高度同一个判据:最后一句没有下一句时照样占位,下面的进度条和控制键不上挪。见 05 章决策 75。
            expectEqual(sourceHas(view, "if controller.showsExpandedLyricPreview {\n                Text(nextLineDisplayText.isEmpty ? \" \" : LyricTextDirection.directed(nextLineDisplayText))"),
                        true, "灵动岛接线: 展开区最后一句时下一句那一行留空占位")
            expectEqual(view.contains("if controller.showsExpandedLyricPreview, !nextLineDisplayText.isEmpty"), false,
                        "灵动岛接线: 展开区下一句为空时不再拿掉那一行")
        }

        // 跟随封面背景:换图两层交叉淡入,旧图不透明地留在下面 —— 直接换 Image 内容会让旧图当场消失、
        // 露出打底色,同一首歌换上高清封面时整卡暗一下再亮回来(真机逐帧:均值 −7.6 再 +7.7)。
        do {
            let v = notchCardSource {
                (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("lyrimuse/UI/" + $0), encoding: .utf8)) ?? ""
            }
            expectEqual(v.contains("NotchCrossfadeBackdrop(image: image, size: size, overlayOpacity: playback.backdropOverlayOpacity)"), true,
                        "封面背景契约: 模糊图走两层交叉淡入,压暗按亮区算")
            expectEqual(v.contains(".overlay(Color.black.opacity(overlayOpacity))")
                            && !v.contains(".overlay(Color.black.opacity(LocalPlaybackSource.notchCoverArtOverlayOpacity))"), true,
                        "封面背景契约: 每层的黑色压暗用传进来的值,不写死固定常量(05 章决策 84)")
            expectEqual(sourceHas(v, "case .solidBlack, .coverArt:\n Color.black\n case .frostedGlass:"), true,
                        "封面背景契约: 跟随封面没有封面时是纯黑,跟机器刘海融成一块")
            expectEqual(v.contains("case .darkGradient, .coverArt:"), false, "封面背景契约: 没有封面时不再退回深色渐变")
            expectEqual(v.contains(".animation(.easeInOut(duration: 0.5), value: playback.blurredArtworkImage)"), false,
                        "封面背景契约: 不再直接换 Image 内容做过渡(会露出打底色)")
            expectEqual(sourceHas(v, "if let back { layer(back) }\n            if let front { layer(front).opacity(frontOpacity) }"), true,
                        "封面背景契约: 旧图在下、不透明;只有新图做透明度动画")
            expectEqual(sourceHas(v, "} completion: {\n                if generation == fadeGeneration { back = nil }"), true,
                        "封面背景契约: 淡完才撤旧图,而且只撤最新那一次的(连着换两次不暗闪)")
        }

        // 卡片外轮廓:照机器刘海 —— 跟刘海一样高时底部圆角 = 高 × 0.25,展开封顶 20;顶边两侧内凹肩膀 = 刘海高 × 0.125。
        expectEqual(O.bottomRadius(height: 32, bodyWidth: 300), 8, "外轮廓: 32pt 高(14 寸刘海)底部圆角 8pt")
        expectEqual(O.bottomRadius(height: 38, bodyWidth: 300), 9.5, "外轮廓: 38pt 高(16 寸刘海)按比例 9.5pt")
        expectEqual(O.bottomRadius(height: 190, bodyWidth: 460), O.maxBottomRadius, "外轮廓: 展开态封顶 20pt")
        expectEqual(O.bottomRadius(height: 60, bodyWidth: 300), 15, "外轮廓: 介于两者之间按高度连续变,展开/收起动画里不跳")
        expectEqual(O.bottomRadius(height: 32, bodyWidth: 10), 5, "外轮廓: 主体太窄时半径不超过半宽(出场动画起始那条缝)")
        expectEqual(O.shoulderRadius(notchHeight: 32), 4, "外轮廓: 32pt 刘海(14 寸)肩膀 4pt")
        expectEqual(O.shoulderRadius(notchHeight: 38), 4.75, "外轮廓: 38pt 刘海(16 寸)肩膀按比例 4.75pt")
        expectEqual(O.shoulder(width: 256, height: 32, notchHeight: 32), 4, "外轮廓: 常规尺寸用标称肩膀")
        expectEqual(O.shoulder(width: 468, height: 190, notchHeight: 38), 4.75, "外轮廓: 展开态肩膀不随卡片变大,只看刘海高度")
        expectEqual(O.shoulder(width: 8, height: 32, notchHeight: 32), 2, "外轮廓: 太窄时肩膀收小,不把主体吃没")
        expectEqual(O.shoulder(width: 256, height: 4, notchHeight: 32), 2, "外轮廓: 太矮时肩膀收小")
        expectEqual(O.shoulder(width: 0, height: 0, notchHeight: 32), 0, "外轮廓: 零尺寸不出负数")
        expectEqual(O.shoulder(width: 256, height: 32, notchHeight: 0), 0, "外轮廓: 刘海高度未知(0)时没有肩膀")
        // 「圆角 / 展开圆角」:三种规则(默认按高度 / 跟随刘海 / 固定),圆角只由这一帧的卡片高度决定。
        expectEqual(Rule(setting: O.defaultRadiusSetting), .proportional, "圆角: 默认的存盘值 → 按高度算")
        expectEqual(Rule(setting: O.notchRadiusSetting), .notch, "圆角: 跟随刘海的存盘值 → 刘海本身的底角")
        expectEqual(Rule(setting: 12), .fixed(12), "圆角: 非负数 → 固定值")
        expectEqual(Rule(setting: 0), .fixed(0), "圆角: 0 是合法的固定值(直角),不当成默认")
        expectEqual(Rule(setting: 99), .fixed(CGFloat(O.customRadiusRange.upperBound)), "圆角: 超出范围夹回上限")
        expectEqual(Rule(setting: -7), .proportional, "圆角: 认不出的负数按默认")
        expectEqual(O.notchCornerRadius(notchHeight: 32), 8, "圆角: 跟随刘海 = 32pt 刘海的 8pt 底角")
        expectEqual(O.notchCornerRadius(notchHeight: 38), 9.5, "圆角: 16 寸 38pt 刘海 9.5pt")
        expectEqual(O.proportionalRadius(height: 76), 19, "圆角: 默认按高度,76pt 卡片 19pt")
        expectEqual(O.cornerProfile(collapsedSetting: O.defaultRadiusSetting, expandedSetting: O.defaultRadiusSetting,
                                    collapsedHeight: 76, expandedHeight: 190, notchHeight: 32, isExpanded: false) == nil, true,
                    "圆角: 两个都是默认时交给形状按高度算,跟没有这两个设置时一样")
        // 跟随刘海:没展开、展开、中间的尺寸动画,全程同一个值。
        let notchBoth = O.cornerProfile(collapsedSetting: O.notchRadiusSetting, expandedSetting: O.notchRadiusSetting,
                                        collapsedHeight: 76, expandedHeight: 190, notchHeight: 32, isExpanded: true)!
        for h in [32, 76, 120, 190] as [CGFloat] {
            expectEqual(notchBoth.radius(height: h), 8, "圆角: 两态都跟随刘海,高 \(h) 也是 8")
        }
        // 只改展开那一态:没展开的卡片(以及出场动画那几帧更矮的)一点不变 —— 拖「展开圆角」碰不到它。
        let mixed = O.cornerProfile(collapsedSetting: O.defaultRadiusSetting, expandedSetting: 6,
                                    collapsedHeight: 76, expandedHeight: 190, notchHeight: 32, isExpanded: false)!
        for h in [32, 50, 76] as [CGFloat] {
            expectEqual(mixed.radius(height: h), O.proportionalRadius(height: h), "圆角: 改展开那一态,高 \(h) 的没展开卡片照旧按默认")
        }
        expectEqual(mixed.radius(height: 190), 6, "圆角: 展开到底就是「展开圆角」的值")
        expectEqual(mixed.radius(height: 133), (O.proportionalRadius(height: 133) + 6) / 2,
                    "圆角: 尺寸动画走到一半,两条规则(都按这一帧的高度算)各占一半")
        // 两态一样高(展开区什么都不显示):按形态挑。
        let flat = O.cornerProfile(collapsedSetting: 4, expandedSetting: 10, collapsedHeight: 76, expandedHeight: 76,
                                   notchHeight: 32, isExpanded: true)!
        expectEqual(flat.radius(height: 76), 10, "圆角: 两态一样高时按当前形态挑规则")
        // 设了圆角时画多大:上限是「卡片高 − 肩膀」(侧边整段是圆弧),不是半高 —— 32pt 卡片能到 28,不停在 16。
        expectEqual(O.clampedCornerRadius(28, height: 32, bodyWidth: 244, shoulder: 4), 28, "圆角夹取: 32pt 卡片画得出 28")
        expectEqual(O.clampedCornerRadius(30, height: 32, bodyWidth: 244, shoulder: 4), 28, "圆角夹取: 再大停在 高 − 肩膀")
        expectEqual(O.clampedCornerRadius(20, height: 133, bodyWidth: 30, shoulder: 4), 15, "圆角夹取: 太窄时按主体半宽")
        expectEqual(O.clampedCornerRadius(-3, height: 32, bodyWidth: 244, shoulder: 4), 0, "圆角夹取: 不出负数")
        expectEqual(O.clampedCornerRadius(8, height: 3, bodyWidth: 244, shoulder: 1.5), 1.5, "圆角夹取: 出场动画只有一条缝时收小")
        expectEqual(O.cornerRadiusLimit(height: 32, notchHeight: 32), 28, "圆角上限: 32pt 刘海、32pt 卡片 = 28")
        expectEqual(O.cornerRadiusLimit(height: 38, notchHeight: 38), 33.25, "圆角上限: 16 寸 38pt = 38 − 4.75")
        expectEqual(O.customRadiusRange(cardHeight: 32, notchHeight: 32), 0...28, "圆角滑杆: 关着歌词行(32pt)拖到 28 为止")
        expectEqual(O.customRadiusRange(cardHeight: 50, notchHeight: 32), O.customRadiusRange, "圆角滑杆: 卡片够高时就是整段 0～32")
        expectEqual(O.customRadiusRange(cardHeight: 38, notchHeight: 38), O.customRadiusRange, "圆角滑杆: 上限取整后再跟 32 取小")
        expectEqual(O.customRadiusRange(cardHeight: 0, notchHeight: 0), 0...1, "圆角滑杆: 量不到屏幕时也是个能用的区间")
        // 滑杆上每一格都真的会动(没有拖了不变的那一段):32pt 卡片从 0 到上限,画出来的圆角就是滑杆上的值。
        let plateauRange = O.customRadiusRange(cardHeight: 32, notchHeight: 32)
        let shoulder32 = O.shoulder(width: 252, height: 32, notchHeight: 32)
        let drawn = stride(from: plateauRange.lowerBound, through: plateauRange.upperBound, by: 1).map {
            O.clampedCornerRadius(CGFloat($0), height: 32, bodyWidth: 252 - 2 * shoulder32, shoulder: shoulder32)
        }
        expectEqual(drawn, stride(from: plateauRange.lowerBound, through: plateauRange.upperBound, by: 1).map { CGFloat($0) },
                    "圆角滑杆: 32pt 卡片上滑杆每一格画出来都不一样")
        // 默认那套本来就在这个上限以下,两项里有一项是默认、走到 clampedCornerRadius 时也不会被夹变。
        for h in [2, 4, 8, 16, 32, 50, 76, 133, 190] as [CGFloat] {
            expectEqual(O.proportionalRadius(height: h) <= O.cornerRadiusLimit(height: h, notchHeight: 32), true,
                        "圆角夹取: 默认那套(高 \(h))不会被新上限夹")
        }
        // 换歌翻牌:掉歌名只认真的换了一首。
        let songA = DR.key(title: "晴天", artist: "周杰伦", isAdBreak: false)
        expectEqual(DR.shouldDrop(previousKey: nil, title: "晴天", artist: "周杰伦", isAdBreak: false), false,
                    "换歌翻牌: 这个实例看到的第一首不掉")
        expectEqual(DR.shouldDrop(previousKey: songA, title: "夜曲", artist: "周杰伦", isAdBreak: false), true,
                    "换歌翻牌: 换了一首掉")
        expectEqual(DR.shouldDrop(previousKey: songA, title: "晴天", artist: "周杰伦", isAdBreak: false), false,
                    "换歌翻牌: 同一首(单曲循环从头放)不掉")
        expectEqual(DR.shouldDrop(previousKey: DR.key(title: "", artist: "", isAdBreak: false), title: "夜曲",
                                  artist: "周杰伦", isAdBreak: false), false, "换歌翻牌: 从没在放到开始放不掉")
        expectEqual(DR.shouldDrop(previousKey: songA, title: "Advertisement", artist: "", isAdBreak: true), false,
                    "换歌翻牌: 广告不掉")
        expectEqual(DR.shouldDrop(previousKey: DR.key(title: "晴天", artist: "周杰伦", isAdBreak: true), title: "晴天",
                                  artist: "周杰伦", isAdBreak: false), true,
                    "换歌翻牌: 广告结束回到歌掉(哪怕跟广告同名)")
        expectEqual(DR.shouldDrop(previousKey: songA, title: "", artist: "周杰伦", isAdBreak: false), false,
                    "换歌翻牌: 没有歌名不掉")
        // 换歌翻牌:揭晓时条子里还露着的那条被新的推出去;收回开始超过 replaceWindow 就当条子收着。
        let shownDrop = NotchTrackDrop(id: 1, title: "晴天", artist: "周杰伦")
        let clearedAt = Date(timeIntervalSince1970: 500)
        let pushedOut = NotchTrackDrop.Replaced(title: "晴天", artist: "周杰伦")
        expectEqual(DR.replaced(showing: shownDrop, cleared: nil, clearedAt: nil, now: clearedAt), pushedOut,
                    "换歌翻牌: 停着时又换了一首,新的把旧的推出去")
        expectEqual(DR.replaced(showing: nil, cleared: shownDrop, clearedAt: clearedAt, now: clearedAt + 0.1), pushedOut,
                    "换歌翻牌: 刚开始收回(还没缩进顶行)时揭晓,照推出去处理")
        expectEqual(DR.replaced(showing: nil, cleared: shownDrop, clearedAt: clearedAt, now: clearedAt + DR.replaceWindow + 0.01), nil,
                    "换歌翻牌: 收回超过 replaceWindow,条子当收着,新的跟着条子拉出来")
        expectEqual(DR.replaced(showing: nil, cleared: nil, clearedAt: nil, now: clearedAt), nil,
                    "换歌翻牌: 条子从没露过,新的跟着条子拉出来")
        expectEqual(DR.revealOpacity(progress: 0), 0, "换歌翻牌: 条子收着时字透明")
        expectEqual(abs(DR.revealOpacity(progress: 0.4) - 0.5) < 1e-9, true, "换歌翻牌: 拉开不到一半时字半透明")
        expectEqual(DR.revealOpacity(progress: 0.8), 1, "换歌翻牌: 拉开四分之三起字全显")
        expectEqual(DR.revealOpacity(progress: 1.04), 1, "换歌翻牌: 弹簧略过拉满时不透明度不超过 1")
        // 换歌翻牌:开着歌词行时歌名停到第一句出来之前,第一句马上就来不掉(05 章决策 72)。
        func near(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 1e-9 } ?? false }
        expectEqual(near(DR.holdSeconds, 2.8), true, "换歌翻牌: 停 2.8 秒")
        expectEqual(near(DR.hold(secondsUntilLyrics: nil), 2.8), true, "换歌翻牌: 算不出离第一句多久,停满")
        expectEqual(near(DR.hold(secondsUntilLyrics: 12), 2.8), true, "换歌翻牌: 前奏够长,停满")
        expectEqual(near(DR.hold(secondsUntilLyrics: 2.0), 1.65), true, "换歌翻牌: 第一句前 0.35 秒收")
        expectEqual(near(DR.hold(secondsUntilLyrics: 1.35), 1.0), true, "换歌翻牌: 刚好能停 1 秒,照掉")
        expectEqual(DR.hold(secondsUntilLyrics: 1.3) == nil, true, "换歌翻牌: 停不到 1 秒,不掉歌名")
        expectEqual(DR.hold(secondsUntilLyrics: 0) == nil, true, "换歌翻牌: 歌词行已经在显示一句,不掉歌名")
        expectEqual(DR.hold(secondsUntilLyrics: -4) == nil, true, "换歌翻牌: 第一句已经唱过,不掉歌名")
        expectEqual(DR.secondsUntilLyrics(showingLine: true, pastFirstLine: true, firstLineMs: nil, lyricsPositionMs: nil, rate: 0),
                    0, "离第一句几秒: 正在显示一句是 0")
        expectEqual(near(DR.secondsUntilLyrics(showingLine: false, pastFirstLine: false, firstLineMs: 3_000,
                                               lyricsPositionMs: 1_200, rate: 1), 1.8), true,
                    "离第一句几秒: 第一句时间戳减当前位置")
        expectEqual(near(DR.secondsUntilLyrics(showingLine: false, pastFirstLine: false, firstLineMs: 3_000,
                                               lyricsPositionMs: 1_000, rate: 2), 1.0), true,
                    "离第一句几秒: 按播放速率折算")
        expectEqual(DR.secondsUntilLyrics(showingLine: false, pastFirstLine: false, firstLineMs: 3_000,
                                          lyricsPositionMs: 1_000, rate: 0) == nil, true, "离第一句几秒: 没在走,算不出")
        expectEqual(DR.secondsUntilLyrics(showingLine: false, pastFirstLine: false, firstLineMs: nil,
                                          lyricsPositionMs: 1_000, rate: 1) == nil, true, "离第一句几秒: 没有带时间戳的歌词,算不出")
        expectEqual(DR.secondsUntilLyrics(showingLine: false, pastFirstLine: false, firstLineMs: 3_000,
                                          lyricsPositionMs: nil, rate: 1) == nil, true, "离第一句几秒: 没有播放位置,算不出")
        expectEqual(DR.secondsUntilLyrics(showingLine: false, pastFirstLine: true, firstLineMs: 3_000,
                                          lyricsPositionMs: 60_000, rate: 1) == nil, true,
                    "离第一句几秒: 过了第一句、停在间奏占位上,算不出")
        // 换歌翻牌:声音还没走起来(加载、前贴片广告)时先不判,走起来那一拍按那时的曲目判。每拍是(歌名, 广告, 在等开播)。
        func dropOutcomes(_ ticks: [(String, Bool, Bool)]) -> [NotchTrackDropTracker.Outcome] {
            var tracker = NotchTrackDropTracker()
            return ticks.map { tracker.observe(title: $0.0, artist: "周杰伦", isAdBreak: $0.1, isWaitingToPlay: $0.2) }
        }
        expectEqual(dropOutcomes([("夜曲", false, false), ("晴天", false, true), ("晴天", true, true), ("晴天", false, false)]),
                    [.clear, .clear, .clear, .drop], "换歌翻牌: 前贴片广告(先加载、广告标记晚到)只在正片走起来时掉一次")
        expectEqual(dropOutcomes([("夜曲", false, false), ("晴天", false, true), ("晴天", false, false)]),
                    [.clear, .clear, .drop], "换歌翻牌: 没有广告时等加载完、声音走起来再掉")
        expectEqual(dropOutcomes([("夜曲", false, false), ("晴天", false, true), ("七里香", false, true), ("七里香", false, false)]),
                    [.clear, .clear, .clear, .drop], "换歌翻牌: 加载中又换了一首,只掉真放起来的那首")
        expectEqual(dropOutcomes([("夜曲", false, false), ("晴天", false, false), ("晴天", false, true), ("晴天", false, false)]),
                    [.clear, .drop, .none, .none], "换歌翻牌: 同一首中途卡住又接着走不再掉")
        expectEqual(dropOutcomes([("晴天", false, true), ("晴天", false, false)]), [.clear, .clear],
                    "换歌翻牌: 第一首等到走起来也不掉")
        expectEqual(dropOutcomes([("夜曲", false, false), ("晴天", true, false), ("晴天", false, false)]),
                    [.clear, .clear, .drop], "换歌翻牌: 广告期间暂停着(不算在等)也只在回到歌时掉")
        // 换歌翻牌:封面等新图到了才翻,旧图(含退回来的上一首系统封面)不算;同一张画面不翻。
        let t0 = Date(timeIntervalSince1970: 1_000)
        let samePicture: (Int, Int) -> Bool = { $0 / 10 == $1 / 10 }  // 十位相同 = 同一张画面
        var flipper = NotchIntFlipPlanner(shown: .artwork(10))
        flipper.trackChanged(staleArtwork: [10, 11], now: t0)
        expectEqual(flipper.update(target: .artwork(11), now: t0, samePicture: samePicture), nil,
                    "翻牌: 换歌后退回上一首的系统封面(旧图),先不换")
        expectEqual(flipper.shown, .artwork(10), "翻牌: 等新封面期间接着显示原来那张")
        expectEqual(flipper.recheckAt, t0.addingTimeInterval(NotchIntFlipPlanner.awaitWindow), "翻牌: 等不来就到点再看一眼")
        flipper.reveal()
        expectEqual(flipper.update(target: .artwork(20), now: t0 + 0.5, samePicture: samePicture), .flip,
                    "翻牌: 新封面到了翻")
        expectEqual(flipper.update(target: .artwork(21), now: t0 + 1, samePicture: samePicture), .cut,
                    "翻牌: 之后换上的高清版原地换,不再翻")
        var sameAlbum = NotchIntFlipPlanner(shown: .artwork(30))
        sameAlbum.trackChanged(staleArtwork: [30], now: t0)
        sameAlbum.reveal()
        expectEqual(sameAlbum.update(target: .artwork(31), now: t0 + 0.4, samePicture: samePicture), .cut,
                    "翻牌: 同一张专辑的下一首(同一张画面)不翻")
        var noArtwork = NotchIntFlipPlanner(shown: .artwork(40))
        noArtwork.trackChanged(staleArtwork: [40], now: t0)
        noArtwork.reveal()
        expectEqual(noArtwork.update(target: .empty, now: t0 + 1, samePicture: samePicture), nil,
                    "翻牌: 刚换歌就没图了,先留几秒等新封面")
        expectEqual(noArtwork.update(target: .empty, now: t0 + NotchIntFlipPlanner.shortHold, samePicture: samePicture), .fade,
                    "翻牌: 等不来就淡出")
        expectEqual(noArtwork.update(target: .artwork(50), now: t0 + 6, samePicture: samePicture), .fade,
                    "翻牌: 从没图到有图淡入,不翻")
        var adBreak = NotchIntFlipPlanner(shown: .artwork(60))
        adBreak.trackChanged(staleArtwork: [60], now: t0)
        expectEqual(adBreak.update(target: .adIcon, now: t0, samePicture: samePicture), .cut,
                    "翻牌: 进广告直接换成喇叭")
        adBreak.trackChanged(staleArtwork: [61], now: t0 + 30)
        adBreak.reveal()
        expectEqual(adBreak.update(target: .artwork(61), now: t0 + 30, samePicture: samePicture), nil,
                    "翻牌: 广告刚结束、封面还是旧图,先留着喇叭")
        expectEqual(adBreak.update(target: .artwork(70), now: t0 + 31, samePicture: samePicture), .flip,
                    "翻牌: 新封面到了,喇叭翻成封面")
        var adLate = NotchIntFlipPlanner(shown: .adIcon)
        adLate.trackChanged(staleArtwork: [61], now: t0)
        adLate.reveal()
        expectEqual(adLate.update(target: .artwork(61), now: t0 + NotchIntFlipPlanner.shortHold, samePicture: samePicture), .flip,
                    "翻牌: 新封面迟迟不来,喇叭最多留几秒")
        var expired = NotchIntFlipPlanner(shown: .artwork(80))
        expired.trackChanged(staleArtwork: [80], now: t0)
        expectEqual(expired.update(target: .artwork(90), now: t0 + NotchIntFlipPlanner.awaitWindow + 1, samePicture: samePicture), .cut,
                    "翻牌: 换歌太久之后才来的图原地换")
        var steady = NotchIntFlipPlanner(shown: .artwork(100))
        expectEqual(steady.update(target: .artwork(110), now: t0, samePicture: samePicture), .cut,
                    "翻牌: 没换歌时换图原地换")
        // 前贴片广告报的就是接下来那首(Kaset):广告结束回到的还是这首,广告期间到的封面不算旧图。
        var preRoll = NotchIntFlipPlanner(shown: .artwork(120))
        preRoll.trackChanged(staleArtwork: [120], now: t0)
        expectEqual(preRoll.update(target: .adIcon, now: t0 + 2, samePicture: samePicture), .cut,
                    "翻牌: 前贴片广告开始换成喇叭")
        preRoll.adBreakEnded(now: t0 + 8)
        expectEqual(preRoll.update(target: .artwork(121), now: t0 + 8, samePicture: samePicture), nil,
                    "翻牌: 前贴片广告结束,喇叭等正片揭晓")
        preRoll.reveal()
        expectEqual(preRoll.update(target: .artwork(121), now: t0 + 8.3, samePicture: samePicture), .flip,
                    "翻牌: 前贴片广告结束、这首的封面广告期间就到了,正片揭晓那一拍翻成封面")
        var preRollEarly = NotchIntFlipPlanner(shown: .artwork(140))
        preRollEarly.trackChanged(staleArtwork: [140], now: t0)
        expectEqual(preRollEarly.update(target: .artwork(141), now: t0 + 0.5, samePicture: samePicture), nil,
                    "翻牌: 加载时这首的封面先到了,还没揭晓先不翻")
        _ = preRollEarly.update(target: .adIcon, now: t0 + 2, samePicture: samePicture)
        preRollEarly.adBreakEnded(now: t0 + 20)
        preRollEarly.reveal()
        expectEqual(preRollEarly.update(target: .artwork(141), now: t0 + 20.3, samePicture: samePicture), .flip,
                    "翻牌: 封面进广告前就到了,正片揭晓那一拍翻回来")
        var preRollLate = NotchIntFlipPlanner(shown: .artwork(130))
        preRollLate.trackChanged(staleArtwork: [130], now: t0)
        _ = preRollLate.update(target: .adIcon, now: t0 + 2, samePicture: samePicture)
        preRollLate.adBreakEnded(now: t0 + 8)
        expectEqual(preRollLate.update(target: .artwork(130), now: t0 + 8, samePicture: samePicture), nil,
                    "翻牌: 前贴片广告结束、手上还是上一首的封面,先留着喇叭")
        expectEqual(preRollLate.recheckAt, t0.addingTimeInterval(8 + NotchIntFlipPlanner.shortHold), "翻牌: 广告结束后从结束那一刻重新计时")
        preRollLate.reveal()
        expectEqual(preRollLate.update(target: .artwork(131), now: t0 + 9, samePicture: samePicture), .flip,
                    "翻牌: 广告结束后新封面到了翻成封面")
        // 换歌翻牌的揭晓:换歌后封面等控制器揭晓(歌名掉下来的那一拍)才换;换成喇叭不等;揭晓等满 awaitWindow 还没来就原地换。
        var revealLater = NotchIntFlipPlanner(shown: .artwork(150))
        revealLater.trackChanged(staleArtwork: [150], now: t0)
        expectEqual(revealLater.update(target: .artwork(160), now: t0 + 0.2, samePicture: samePicture), nil,
                    "揭晓: 新封面比揭晓先到,先不翻")
        expectEqual(revealLater.shown, .artwork(150), "揭晓: 揭晓之前接着显示原来那张")
        revealLater.reveal()
        expectEqual(revealLater.update(target: .artwork(160), now: t0 + 0.3, samePicture: samePicture), .flip,
                    "揭晓: 揭晓那一拍翻")
        var revealFirst = NotchIntFlipPlanner(shown: .artwork(170))
        revealFirst.trackChanged(staleArtwork: [170], now: t0)
        revealFirst.reveal()
        expectEqual(revealFirst.update(target: .artwork(180), now: t0 + 1.2, samePicture: samePicture), .flip,
                    "揭晓: 先揭晓的,新封面一到就翻")
        var adNotGated = NotchIntFlipPlanner(shown: .artwork(190))
        adNotGated.trackChanged(staleArtwork: [190], now: t0)
        expectEqual(adNotGated.update(target: .adIcon, now: t0 + 0.1, samePicture: samePicture), .cut,
                    "揭晓: 换成喇叭不等揭晓")
        var fadeIn = NotchIntFlipPlanner(shown: .empty)
        fadeIn.trackChanged(staleArtwork: [], now: t0)
        expectEqual(fadeIn.update(target: .artwork(200), now: t0 + 0.2, samePicture: samePicture), nil,
                    "揭晓: 上一首没封面,这首的封面也等揭晓再淡入")
        fadeIn.reveal()
        expectEqual(fadeIn.update(target: .artwork(200), now: t0 + 0.3, samePicture: samePicture), .fade,
                    "揭晓: 揭晓那一拍淡入")
        var neverRevealed = NotchIntFlipPlanner(shown: .artwork(210))
        neverRevealed.trackChanged(staleArtwork: [210], now: t0)
        expectEqual(neverRevealed.update(target: .artwork(220), now: t0 + 1, samePicture: samePicture), nil,
                    "揭晓: 迟迟不揭晓,先不翻")
        expectEqual(neverRevealed.recheckAt, t0.addingTimeInterval(NotchIntFlipPlanner.awaitWindow), "揭晓: 等不来揭晓,到点再看一眼")
        expectEqual(neverRevealed.update(target: .artwork(220), now: t0 + NotchIntFlipPlanner.awaitWindow, samePicture: samePicture), .cut,
                    "揭晓: 等满 awaitWindow 还没揭晓,原地换")
        // 控制器那一侧:判成要掉时等这首的封面,封面到了跟掉歌名同一拍;最多等 artworkWait;判成不掉当场揭晓。
        var gate = RG()
        gate.trackChanged()
        expectEqual(gate.decided(key: "B", wantsDrop: true, now: t0), nil, "揭晓: 判成要掉、封面还没到,先等")
        expectEqual(gate.deadline, t0.addingTimeInterval(RG.artworkWait), "揭晓: 最多等 artworkWait")
        expectEqual(gate.artworkArrived(), RG.Reveal(key: "B", drops: true), "揭晓: 封面到了,掉歌名跟翻封面同一拍")
        expectEqual(gate.artworkArrived(), nil, "揭晓: 揭晓过了,之后再换图不再揭晓")
        gate.trackChanged()
        _ = gate.artworkArrived()
        expectEqual(gate.decided(key: "C", wantsDrop: true, now: t0 + 5), RG.Reveal(key: "C", drops: true),
                    "揭晓: 封面比判定先到,判定那一拍就揭晓")
        gate.trackChanged()
        _ = gate.decided(key: "D", wantsDrop: true, now: t0 + 10)
        expectEqual(gate.artworkWaitExpired(), RG.Reveal(key: "D", drops: true), "揭晓: 封面等不来,到点先掉歌名")
        expectEqual(gate.deadline, nil, "揭晓: 到点揭晓之后不再等")
        gate.trackChanged()
        expectEqual(gate.decided(key: "E", wantsDrop: false, now: t0 + 20), RG.Reveal(key: "E", drops: false),
                    "揭晓: 判成不掉(第一首、广告、开关关着、卡片看不见),当场揭晓")
        gate.trackChanged()
        _ = gate.decided(key: "F", wantsDrop: true, now: t0 + 30)
        gate.trackChanged()
        expectEqual(gate.artworkArrived(), nil, "揭晓: 等封面时又换了一首,上一次判定作废")
        expectEqual(gate.artworkWaitExpired(), nil, "揭晓: 作废的判定到点也不揭晓")
        var preRollGate = RG()
        preRollGate.trackChanged()
        _ = preRollGate.artworkArrived()
        expectEqual(preRollGate.decided(key: "ad:G", wantsDrop: false, now: t0), RG.Reveal(key: "ad:G", drops: false),
                    "揭晓: 前贴片广告那一拍判成不掉,当场揭晓")
        expectEqual(preRollGate.decided(key: "G", wantsDrop: true, now: t0 + 20), RG.Reveal(key: "G", drops: true),
                    "揭晓: 前贴片广告结束、歌名没变,封面广告期间就到了,正片那一拍就掉歌名")
        let flipViewSrc = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("lyrimuse/UI/NotchTrackChangeViews.swift"),
            encoding: .utf8)) ?? ""
        expectEqual(flipViewSrc.contains("if !old.isAdBreak, new.isAdBreak { trackBeforeAd = old.track }")
                    && flipViewSrc.contains("new.track == trackBeforeAd {")
                    && flipViewSrc.contains("planner.adBreakEnded(now: now)"), true,
                    "翻牌契约: 广告结束回到进广告前那首,走「广告结束」不走「换歌」")
        // 换歌翻牌:同一张图的两种分辨率算同一张,不同封面不算。
        func syntheticCover(side: Int, paint: (CGContext, CGFloat) -> Void) -> CGImage? {
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            paint(ctx, CGFloat(side))
            return ctx.makeImage()
        }
        let gradient: (CGContext, CGFloat) -> Void = { ctx, s in
            for x in 0..<Int(s) {
                let f = CGFloat(x) / s
                ctx.setFillColor(red: f, green: 0.35, blue: 1 - f, alpha: 1)
                ctx.fill(CGRect(x: CGFloat(x), y: 0, width: 1, height: s))
            }
        }
        let split: (CGContext, CGFloat) -> Void = { ctx, s in
            ctx.setFillColor(red: 0.1, green: 0.8, blue: 0.3, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: s, height: s / 2))
            ctx.setFillColor(red: 0.05, green: 0.05, blue: 0.08, alpha: 1)
            ctx.fill(CGRect(x: 0, y: s / 2, width: s, height: s / 2))
        }
        if let big = syntheticCover(side: 600, paint: gradient).flatMap(ArtworkFingerprint.init(image:)),
           let small = syntheticCover(side: 90, paint: gradient).flatMap(ArtworkFingerprint.init(image:)),
           let other = syntheticCover(side: 600, paint: split).flatMap(ArtworkFingerprint.init(image:)) {
            expectEqual(big.isSamePicture(as: small), true, "封面指纹: 同一张图的高清 / 低清两份算同一张")
            expectEqual(big.isSamePicture(as: other), false, "封面指纹: 不同的封面不算同一张")
        } else {
            expectEqual(false, true, "封面指纹: 合成图建不出来")
        }
        // 换歌翻牌那枚音符:封面里最鲜艳的那种颜色,调亮到深底上读得清;封面里没有够鲜艳的颜色就是 nil(画白)。
        let vividSide = ArtworkVividColor.side
        let vividCount = vividSide * vividSide
        func vividPixels(_ fill: (Int) -> (UInt8, UInt8, UInt8)) -> [UInt8] {
            var out = [UInt8]()
            out.reserveCapacity(vividCount * 4)
            for i in 0..<vividCount {
                let c = fill(i)
                out += [c.0, c.1, c.2, 255]
            }
            return out
        }
        let redOnGray = vividPixels { $0 < vividCount / 10 ? (200, 30, 40) : (120, 118, 115) }
        if let red = ArtworkVividColor.color(rgba: redOnGray) {
            expectEqual(red.r > red.g && red.r > red.b, true, "音符色: 灰封面上一块红,取到的是红")
            var sum = (r: 0.0, g: 0.0, b: 0.0)
            for i in stride(from: 0, to: redOnGray.count, by: 4) {
                sum.r += Double(redOnGray[i])
                sum.g += Double(redOnGray[i + 1])
                sum.b += Double(redOnGray[i + 2])
            }
            let overlay = NotchBackdropTone.bright(rgba: redOnGray)?.overlayOpacity ?? 1
            let dim = (1 - overlay) / Double(vividCount) / 255
            let backdrop = LocalPlaybackSource.relativeLuminance(r: sum.r * dim, g: sum.g * dim, b: sum.b * dim)
            let own = LocalPlaybackSource.relativeLuminance(r: red.r, g: red.g, b: red.b)
            expectEqual(LocalPlaybackSource.contrastRatio(backdrop, own) >= 4.5 - 1e-6, true,
                        "音符色: 跟压暗后的封面底拉开 4.5:1")
            expectEqual(own > 0.3, true, "音符色: 调成亮色,不是封面里原来那块暗红")
        } else {
            expectEqual(false, true, "音符色: 灰封面上一块红,应该取得到")
        }
        expectEqual(ArtworkVividColor.color(rgba: vividPixels { _ in (128, 128, 128) }) == nil, true,
                    "音符色: 纯灰封面没有鲜艳色,画白")
        expectEqual(ArtworkVividColor.color(rgba: vividPixels { $0 < vividCount / 100 ? (220, 20, 30) : (40, 40, 40) }) == nil,
                    true, "音符色: 鲜艳的像素不到 2% 不算")
        // 进度线那档(`Tone.deep`):红占三成五的灰封面取到的是不偏白的红,对比只留 2:1(没颜色的占到七成时整张算灰,见下面)。
        let redOnGrayFifth = vividPixels { $0 < vividCount * 35 / 100 ? (200, 30, 40) : (120, 118, 115) }
        if let deep = ArtworkVividColor.color(rgba: redOnGrayFifth, tone: .deep),
           let note = ArtworkVividColor.color(rgba: redOnGrayFifth) {
            let maxC = max(deep.r, deep.g, deep.b), minC = min(deep.r, deep.g, deep.b)
            expectEqual(deep.r > deep.g && deep.r > deep.b && (maxC - minC) / maxC > 0.7 && minC < note.g, true,
                        "进度线色: 灰封面上一块红,取到不偏白的红(比音符色更深,最暗那一路明显更低)")
        } else {
            expectEqual(false, true, "进度线色: 灰封面上一块红,应该取得到")
        }
        // 浅灰底红字:卡片对亮封面压得更深(`NotchBackdropTone.overlayOpacity`),底色按它估,进度线取到的是红、不被提成粉。
        let redOnWhite = vividPixels { $0 < vividCount * 35 / 100 ? (200, 30, 40) : (200, 200, 200) }
        if let deep = ArtworkVividColor.color(rgba: redOnWhite, tone: .deep) {
            expectEqual(deep.r > 0.8 && deep.g < 0.2 && deep.b < 0.2, true,
                        "进度线色: 浅灰底红字的封面取到红,不是粉(底色按卡片实际压暗估)")
        } else {
            expectEqual(false, true, "进度线色: 浅灰底红字的封面应该取得到")
        }
        // 大片暗蓝紫上一块亮洋红:音符色取最亮最艳的洋红,进度线取整体的紫(蓝 > 红)。
        let violetWithMagenta = vividPixels { i in
            i < vividCount * 4 / 10 ? (60, 40, 140) : i < vividCount * 65 / 100 ? (230, 40, 200) : (30, 28, 34)
        }
        if let deep = ArtworkVividColor.color(rgba: violetWithMagenta, tone: .deep),
           let note = ArtworkVividColor.color(rgba: violetWithMagenta) {
            expectEqual(note.r > note.b, true, "音符色: 蓝紫混洋红的封面取最亮的洋红")
            expectEqual(deep.b > deep.r && deep.r > deep.g, true, "进度线色: 蓝紫混洋红的封面取整体的紫,不是洋红")
        } else {
            expectEqual(false, true, "进度线色: 蓝紫混洋红的封面应该取得到")
        }
        // 封面七成以上没有颜色(染青的黑白照上一小块橙、灰底上一成红、黑底两成红字、黑白底上零碎的橙和紫):进度线取整张
        // 带一点色调的灰,不挑点缀色;彩色占到三成五(黑底大块红字)仍取红;深藏青大片配一块肤色仍取蓝。见 05 章决策 115、119。
        let tintedGrayWithOrange = vividPixels { i in
            i < vividCount * 3 / 100 ? (204, 128, 51) : i < vividCount * 30 / 100 ? (38, 62, 62) : (150, 150, 150)
        }
        if let deep = ArtworkVividColor.color(rgba: tintedGrayWithOrange, tone: .deep) {
            let maxC = max(deep.r, deep.g, deep.b), minC = min(deep.r, deep.g, deep.b)
            expectEqual(maxC - minC < 0.15 && maxC > 0.3, true, "进度线色: 染青的黑白照上一块橙,取到看得见的灰,不是橙也不是青")
        } else {
            expectEqual(false, true, "进度线色: 大部分没颜色的封面也给一种灰,不是 nil")
        }
        if let deep = ArtworkVividColor.color(rgba: redOnGray, tone: .deep) {
            expectEqual(max(deep.r, deep.g, deep.b) - min(deep.r, deep.g, deep.b) < 0.15, true, "进度线色: 灰底上只占一成的红,线是灰的")
        } else {
            expectEqual(false, true, "进度线色: 灰底上一成红也给一种灰")
        }
        let smallRedOnBlack = vividPixels { $0 < vividCount * 20 / 100 ? (210, 30, 40) : (18, 18, 20) }
        if let deep = ArtworkVividColor.color(rgba: smallRedOnBlack, tone: .deep) {
            let chroma = max(deep.r, deep.g, deep.b) - min(deep.r, deep.g, deep.b)
            expectEqual(deep.r > deep.g && deep.r > deep.b && chroma < 0.25, true, "进度线色: 黑底上只占两成的红字,线是偏红的灰")
        } else {
            expectEqual(false, true, "进度线色: 黑底两成红字也给一种灰")
        }
        let redTextOnBlack = vividPixels { $0 < vividCount * 35 / 100 ? (210, 30, 40) : (18, 18, 20) }
        if let deep = ArtworkVividColor.color(rgba: redTextOnBlack, tone: .deep) {
            expectEqual(deep.r > deep.g * 2 && deep.r > deep.b * 2, true, "进度线色: 黑底上占三成五的红字,仍取红")
        } else {
            expectEqual(false, true, "进度线色: 黑底大块红字应该取得到")
        }
        // 白边、暗底占七成多,零碎的橙(花、烟雾)和暗紫各占一成上下:按饱和度橙更重,但它只是点缀,线是灰的。
        let scatteredOrangeAndViolet = vividPixels { i in
            i < vividCount * 14 / 100 ? (220, 110, 40) : i < vividCount * 25 / 100 ? (90, 60, 150)
                : i < vividCount * 55 / 100 ? (235, 235, 235) : (20, 18, 24)
        }
        if let deep = ArtworkVividColor.color(rgba: scatteredOrangeAndViolet, tone: .deep) {
            expectEqual(max(deep.r, deep.g, deep.b) - min(deep.r, deep.g, deep.b) < 0.15, true,
                        "进度线色: 黑白底上零碎的橙和紫,线是灰的,不是橙")
        } else {
            expectEqual(false, true, "进度线色: 黑白底上零碎的橙和紫也给一种灰")
        }
        let navyWithSkin = vividPixels { i in
            i < vividCount * 15 / 100 ? (220, 160, 120) : i < vividCount * 50 / 100 ? (25, 35, 75) : (20, 20, 22)
        }
        if let deep = ArtworkVividColor.color(rgba: navyWithSkin, tone: .deep) {
            expectEqual(deep.b > deep.r, true, "进度线色: 深藏青大片上一块肤色,仍取蓝")
        } else {
            expectEqual(false, true, "进度线色: 深藏青大片应该取得到")
        }
        if let gold = ArtworkVividColor.color(rgba: vividPixels { _ in (200, 150, 40) }) {
            expectEqual(gold.r >= gold.g && gold.g > gold.b, true, "音符色: 金色封面取到的还是金色")
        } else {
            expectEqual(false, true, "音符色: 金色封面应该取得到")
        }
        // 收听里程碑:单曲 100 / 1,000 / 10,000……;累计不到 1 万时 1,000、5,000,之后每满 1 万。
        expectEqual([99, 100, 101, 500, 1_000, 5_000, 10_000, 100_000].map(MR.isTrackMilestone),
                    [false, true, false, false, true, false, true, true], "里程碑: 单曲只认 100 起的 10 的整数次幂")
        expectEqual([999, 1_000, 2_000, 5_000, 9_000, 10_000, 15_000, 20_000, 30_000].map(MR.isTotalMilestone),
                    [false, true, false, true, false, true, false, true, true], "里程碑: 累计 1,000 / 5,000 / 每满 1 万")
        expectEqual(MR.totalMilestoneCrossed(from: 29_117, to: 29_118), nil, "里程碑: 没跨档不报")
        expectEqual(MR.totalMilestoneCrossed(from: 29_999, to: 30_000), 30_000, "里程碑: 正好到 3 万")
        expectEqual(MR.totalMilestoneCrossed(from: 4_999, to: 5_001), 5_000, "里程碑: 不到 1 万时的 5,000 档")
        expectEqual(MR.totalMilestoneCrossed(from: 900, to: 1_000), 1_000, "里程碑: 1,000 档")
        expectEqual(MR.totalMilestoneCrossed(from: 0, to: 25_000), 20_000, "里程碑: 一次跨好几档只报最大的")
        expectEqual(MR.totalMilestoneCrossed(from: 30_001, to: 30_000), nil, "里程碑: 累计数变小不报")
        func ready(_ enabled: Bool = true, same: Bool = true, playing: Bool = true, ad: Bool = false, visible: Bool = true) -> MR.Readiness {
            MR.readiness(enabled: enabled, sameTrack: same, isPlaying: playing, isAdBreak: ad, surfaceVisible: visible)
        }
        expectEqual([ready(), ready(playing: false), ready(ad: true), ready(visible: false)], [.ready, .hold, .hold, .hold],
                    "里程碑: 到点时没在放、在放广告、灵动岛不在屏都先留着,接着放了再判")
        expectEqual([ready(false), ready(same: false), ready(false, playing: false), ready(same: false, visible: false)], [.drop, .drop, .drop, .drop],
                    "里程碑: 关了、换歌了就不再等")
        var totals = ListenMilestoneLedger()
        expectEqual(totals.takeTotalMilestone(ordinal: 29_118), nil, "里程碑: 第一次看到累计数只记下,不补报之前的档")
        expectEqual(totals.lastSeenTotal, 29_118, "里程碑: 第一次看到就记下基线")
        expectEqual(totals.takeTotalMilestone(ordinal: 29_999), nil, "里程碑: 没到下一档")
        expectEqual(totals.takeTotalMilestone(ordinal: 30_000), 30_000, "里程碑: 跨过 3 万那一首报")
        expectEqual(totals.takeTotalMilestone(ordinal: 30_001), nil, "里程碑: 同一档不报第二次")
        var late = ListenMilestoneLedger(lastSeenTotal: 29_990)
        expectEqual(late.takeTotalMilestone(ordinal: 30_049), 30_000, "里程碑: 晚几十首看到也还报")
        var stale = ListenMilestoneLedger(lastSeenTotal: 15_000)
        expectEqual(stale.takeTotalMilestone(ordinal: 30_200), nil, "里程碑: 跨过太久的档不补")
        expectEqual(stale.lastSeenTotal, 30_200, "里程碑: 不补报也把基线挪到现在")
        var switched = ListenMilestoneLedger(lastSeenTotal: 29_000)
        expectEqual(switched.takeTotalMilestone(ordinal: 900), nil, "里程碑: 累计数大幅变小(换了账号)不报")
        expectEqual(switched.takeTotalMilestone(ordinal: 1_000), 1_000, "里程碑: 换账号后从新的数重新起算")
        var dip = ListenMilestoneLedger(lastSeenTotal: 29_118)
        expectEqual(dip.takeTotalMilestone(ordinal: 29_110), nil, "里程碑: 删了几条记录、累计数小幅变小时不报")
        expectEqual(dip.lastSeenTotal, 29_118, "里程碑: 小幅变小时基线不往回退")
        let k100 = ListenMilestoneLedger.trackKey(familyKey: "稻香|周杰伦", count: 100)
        var tracks = ListenMilestoneLedger()
        expectEqual(tracks.allowsTrack(k100, today: "2026-10-03"), true, "里程碑: 新的一档可以报")
        tracks.recordTrack(k100, today: "2026-10-03")
        expectEqual(tracks.allowsTrack(k100, today: "2026-10-09"), false, "里程碑: 同一首同一档一辈子只报一次")
        tracks.recordTrack("b#100", today: "2026-10-03")
        expectEqual(tracks.allowsTrack("c#100", today: "2026-10-03"), false, "里程碑: 单曲每天最多报两次")
        expectEqual(tracks.allowsTrack("c#100", today: "2026-10-04"), true, "里程碑: 第二天名额重置")
        tracks.recordTrack("c#100", today: "2026-10-04")
        expectEqual(tracks.shownToday, 1, "里程碑: 换天时当天计数从零起")
        let roundTrip = try? JSONDecoder().decode(ListenMilestoneLedger.self, from: JSONEncoder().encode(tracks))
        expectEqual(roundTrip, tracks, "里程碑: 记账存取一来一回不丢东西")
        do {
            let uiDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("lyrimuse/UI")
            func src(_ n: String) -> String { (try? String(contentsOf: uiDir.appendingPathComponent(n), encoding: .utf8)) ?? "" }
            let v = notchCardSource(src), reveal = src("NotchRevealShape.swift"), stageSrc = notchStageSource(src)
            let rootSrc = src("NotchWindowRoot.swift"), liveSrc = src("NotchCornerLive.swift")
            // 四处外形都从 chrome 的 cardOutline + NotchCornerLive 拼同一个形状。
            expectEqual(liveSrc.contains(".card(notchHeight: notchHeight, corner: corner(live), floating: floating)"), true, "外轮廓契约: 外形统一由 NotchCardOutline 拼成 .card")
            expectEqual(v.contains("content.clipShape(outline.shape(live))"), true, "外轮廓契约: 卡片自己那道裁剪用 .card")
            expectEqual(v.contains("func earWidth(cardWidth: CGFloat) -> CGFloat { cardLayout.earWidth(cardWidth: cardWidth) }")
                        && v.contains("let ears = controller.earWidths(cardWidth: proxy.size.width, offset: cardOffset)")
                        && v.contains(".padding(.horizontal, controller.topRowPadding)")
                        && v.contains("cardPadding: controller.topRowPadding,")
                        && sourceHas(stageSrc, "let padding = chrome.topRowPadding\n let ears = chrome.earWidths(cardWidth: width, offset: chrome.cardOffset)"), true,
                        "顶行边距契约: 顶行的 padding、耳宽公式、音浪居中、编辑台耳朵热区读同一个 topRowPadding")
            expectEqual(v.contains("NotchCardClip(enabled: !hostClipsCard, outline: controller.cardOutline)"), true,
                        "外轮廓契约: 卡片裁剪的肩膀按这块屏的刘海高度、圆角按设置")
            expectEqual(sourceHas(v, "style.backdrop(outline: controller.cardOutline, size: size, glassStyle: playback.notchGlassStyle,\ntuning: playback.notchGlassTuning, refreshActive: surfaceVisible && activeCardStyle == .frostedGlass)")
                        && !v.contains("$0.fill(playback.notchCardStyle"), true,
                        "背景契约: 玻璃底部圆角随卡片实际轮廓和动画尺寸变化，肩角由宿主裁切")
            let notchPlaybackBgSrc = (try? String(contentsOf: uiDir.appendingPathComponent("NotchPlayback.swift"),
                                                  encoding: .utf8)) ?? ""
            let coordinatorBgSrc = (try? String(contentsOf: uiDir.deletingLastPathComponent()
                .appendingPathComponent("PlaybackCoordinator.swift"), encoding: .utf8)) ?? ""
            let layersBody = sourceBody("private func backgroundLayers(size: CGSize)", in: v)
            expectEqual(sourceHas(layersBody, "let expanded = playback.notchExpandedCardStyle ?? resting\nbackgroundLayer(style: resting, size: size)\n.animation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {\n$0.opacity(expanded == .frostedGlass && resting != expanded && controller.isExpanded ? 0 : 1)\n}\nif expanded != resting {\nbackgroundLayer(style: expanded, size: size)\n.animation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {\n$0.opacity(controller.isExpanded ? 1 : 0)\n}")
                        && v.contains("backgroundLayers(size: proxy.size)"), true,
                        "展开背景契约: 展开风格不同时叠一层、按展开与否淡入淡出,相同时只画一层(05 章决策 123)")
            // 淡入曲线只套在 opacity 上:整层的 `.animation(_:value:)` 会把展开那一拍这层的尺寸也带走,跟卡片外形那条弹簧对不上。
            expectEqual(!layersBody.isEmpty && !sourceHas(layersBody, "value:"), true,
                        "展开背景契约: 背景叠层不挂按值触发的整层动画,尺寸跟卡片外形同一条弹簧(05 章决策 179)")
            expectEqual(v.contains("controller.isExpanded ? playback.expandedAccent : playback.accent")
                        && notchPlaybackBgSrc.contains("(expanded ?? style) == .coverArt ? (accent ?? .white) : .white")
                        && coordinatorBgSrc.contains(".map { $0 == .coverArt || $1 == .coverArt }"), true,
                        "展开背景契约: 前景按展开与否取那一态的风格;两态有一态跟随封面就按封面背景调对比度")
            expectEqual(reveal.contains("return NotchHangingShape.card(notchHeight: notchHeight, corner: corner, floating: floating).path(in: visible)"), true,
                        "外轮廓契约: 出场裁剪终态与卡片同形(真窗口里只留这一道)")
            expectEqual(sourceHas(reveal, "notchHeight: outline.notchHeight, corner: outline.corner(live),\n notchOffset: outline.notchOffset,"), true,
                        "外轮廓契约: 出场裁剪的圆角也从 NotchCornerLive 取")
            expectEqual(rootSrc.contains(".modifier(NotchRevealClip(widthFraction: state.widthFraction,")
                        && sourceHas(rootSrc, "outline: controller.cardOutline,\n showsEdge: controller.showsCardEdge,\n startWidthFraction: revealStartWidth))"), true,
                        "外轮廓契约: 出场裁剪传的是同一个刘海高度和圆角")
            // 发丝描边和浅投影(05 章决策 150 和 05 章决策 155)。
            let ctrlSrc = src("NotchLyricsWindowController.swift")
            expectEqual(sourceHas(reveal, "NotchCardEdgeShadow(shape: shape, lowRes: lowRes)\n .animation(fade) { $0.opacity(showsEdge ? 1 : 0) }")
                        && sourceHas(reveal, "NotchCardKeyline(shape: shape)\n .animation(fade) { $0.opacity(showsEdge ? 1 : 0) }")
                        && sourceHas(reveal, "shape.stroke(Color.white.opacity(NotchCardEdge.keylineOpacity), lineWidth: 1)\n .clipShape(shape)")
                        && sourceHas(reveal, "shape.stroke(Color.black.opacity(lowRes ? NotchCardEdge.lowResOutlineOpacity : NotchCardEdge.outlineOpacity),")
                        && sourceHas(reveal, "shape.fill(Color.black.opacity(layer.opacity))\n .blur(radius: layer.radius)\n .offset(y: layer.y)")
                        && sourceHas(reveal, ".mask(NotchOutsideShape(inner: shape, outset: NotchCardEdge.windowMargin * 2).fill(style: FillStyle(eoFill: true)))"),
                        true, "卡片边缘: 按 showsEdge 显出内侧白描边、外侧黑描边和两层投影,投影与外描边挖掉卡片本身,跟裁剪是同一个形状")
            expectEqual(sourceHas(ctrlSrc, "let margin = NotchCardEdge.windowMargin\n let size = NSSize(\n width: expandedCardWidth + 2 * margin,")
                        && sourceHas(ctrlSrc, "geo.notchHeight + NotchExpandedMetrics.idlePanelMaxHeight) + margin + geo.island.topMargin)")
                        && sourceHas(ctrlSrc, "x: (geo.centerX - size.width / 2).rounded(.down),\n y: (screen.frame.maxY - geo.drop - size.height).rounded(.down),")
                        && sourceHas(ctrlSrc, "return NSRect(x: window.frame.midX - cardWidth / 2 + cardOffset, y: window.frame.maxY - island.topMargin - cardHeight,")
                        && reveal.components(separatedBy: ".allowsHitTesting(false)").count == 4
                        && !rootSrc.contains(".background(Color") && !rootSrc.contains(".contentShape(Rectangle().inset"), true,
                        "展开边缘: 窗口左右下方留投影余量、左右对称不改卡片在屏幕上的位置;余量里没有命中形状,描边投影不吃点击")
            // 余量装得下投影:最远一层按 3 倍模糊半径加下移量算,超出去会被窗口硬裁成直角残影。
            func number(_ pattern: String) -> [Double] {
                guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
                return re.matches(in: reveal, range: NSRange(reveal.startIndex..., in: reveal)).flatMap { m in
                    (1..<m.numberOfRanges).compactMap { Range(m.range(at: $0), in: reveal).flatMap { Double(reveal[$0]) } }
                }
            }
            let margin = number(#"static let windowMargin: CGFloat = ([0-9.]+)"#).first ?? 0
            let shadowTuples = number(#"\(([0-9.]+), [0-9.]+, ([0-9.]+)\)"#)
            let reach = stride(from: 0, to: shadowTuples.count - 1, by: 2).map { 3 * shadowTuples[$0] + shadowTuples[$0 + 1] }.max() ?? .infinity
            expectEqual(shadowTuples.count >= 4 && margin >= reach, true, "展开边缘: 窗口余量 \(margin) 装得下投影的外沿 \(reach)")
            expectEqual(sourceHas(reveal, "static let strokeFade: ClosedRange<CGFloat> = 3...28")
                        && sourceHas(reveal, "static let shadowFade: ClosedRange<CGFloat> = 14...42")
                        && reveal.components(separatedBy: ".mask(alignment: .top) { NotchTopFadeMask(fade: NotchCardEdge.strokeFade,").count == 3
                        && reveal.components(separatedBy: ".mask(alignment: .top) { NotchTopFadeMask(fade: NotchCardEdge.shadowFade,").count == 2
                        && sourceHas(reveal, "Color.clear.frame(height: fade.lowerBound)\n LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)")
                        && sourceHas(reveal, ".frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)\n .padding(.horizontal, -outset)"), true,
                        "展开边缘: 描边和投影在卡片顶部渐隐,不沿屏幕上沿、刘海和菜单栏走(纯黑风格不露出刘海轮廓)")
            // 编辑台预览挂同一个 NotchRevealClip(终态比例、按预览卡片的形态显描边投影),不另画一套;舞台缩放把两侧投影余量算进去。
            expectEqual(sourceHas(stageSrc, ".environment(\\.notchHostClipsCard, true)\n .modifier(NotchRevealClip(widthFraction: NotchRevealState.settled.widthFraction,\n heightFraction: NotchRevealState.settled.heightFraction,\n outline: chrome.cardOutline,\n showsEdge: chrome.showsCardEdge))")
                        && !stageSrc.contains("NotchCardEdgeShadow") && !stageSrc.contains("NotchCardKeyline")
                        && sourceHas(stageSrc, "let needed = widestCardWidth + 2 * NotchCardEdge.windowMargin\n guard widestCardWidth > 0, needed > stageWidth + 0.5 else { return 1 }\n return stageWidth / needed"), true,
                        "展开边缘: 编辑台预览跟真窗口挂同一道外形裁剪和描边投影,舞台给投影留出两侧余量")
            // 舞台缩放比在小于 1 和 1 之间来回后,预览展开态的头部、多行歌词、播放键会画不出来;缩放前先成组(05 章决策 161)。
            expectEqual(sourceHas(sourceBody("private func stage(stageWidth: CGFloat) -> some View", in: stageSrc),
                                  ".geometryGroup()\n .scaleEffect(scale, anchor: .top)")
                        && stageSrc.components(separatedBy: ".scaleEffect(").count == 2, true,
                        "编辑台缩放: 「屏幕顶端」整组先 geometryGroup 再 scaleEffect,舞台里只有这一处缩放")
            expectEqual(sourceHas(stageSrc, "NotchCardOutlineReader(outline: chrome.cardOutline) {\n            $0.stroke("), true,
                        "外轮廓契约: 编辑台拖宽度那圈虚线跟卡片同形")
            // 圆角按这一帧的高度算,不靠动画插值:两道形状都不该再声明 animatableData(插值的起点会把没展开那张卡片拉成直角再长回来)。
            expectEqual(v.contains("r = NotchOutline.clampedCornerRadius(corner.radius(height: rect.height), height: rect.height,"), true,
                        "圆角契约: 卡片形状按这一帧的高度取圆角、按 高 − 肩膀 夹")
            let shapeDecl: String = {
                guard let a = v.range(of: "struct NotchHangingShape: Shape {"),
                      let b = v.range(of: "\n}\n", range: a.upperBound..<v.endIndex) else { return "" }
                return String(v[a.lowerBound..<b.lowerBound])
            }()
            expectEqual(shapeDecl.isEmpty, false, "圆角契约: 切得出 NotchHangingShape")
            expectEqual(shapeDecl.contains("animatableData") || reveal.contains("animatableData"), false,
                        "圆角契约: 卡片形状与出场裁剪都不靠插值")
            // 空白压成一个空格再比:这两行会随着外面套几层分组改缩进,判据只是参数的配对。
            let stageSquashed = stageSrc.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            expectEqual(stageSquashed.contains("slot: .collapsed, cardHeight: card.cardHeight(expanded: false))")
                        && stageSquashed.contains("slot: .expanded, cardHeight: card.cardHeight(expanded: true))")
                        && stageSrc.contains("slot == .collapsed ? \\.notchCornerRadius : \\.notchExpandedCornerRadius"), true,
                        "圆角契约: 「风格」里两行分别接两个设置,各按自己那一态的卡片高度")
            // 拖动中不写 AppSettings(每一格都会打醒所有观察它的界面),松手才写回;滑杆上限跟着这一态的卡片高度走。
            expectEqual(stageSrc.contains("set: { corners.drag(slot, to: $0) }")
                        && stageSrc.contains("if editing { corners.beginDrag(slot) } else { corners.endDrag() }")
                        && stageSrc.contains("let range = NotchOutline.customRadiusRange(cardHeight: cardHeight, notchHeight: notchHeight, floating: floating)")
                        && stageSrc.contains("), in: range, step: 1, onEditingChanged: { editing in"), true,
                        "圆角契约: 滑杆拖动只改 NotchCornerLive、松手提交,上限按卡片高度")
            expectEqual(sourceHas(stageSrc, ".onDisappear {\n            corners.endDrag()\n            corners.clearHover()\n        }"), true,
                        "圆角契约: 拖到一半、或指针还停在行上时页面没了,值写回去、预览放开")
            let dragBody = sourceBody("func drag(_ slot: NotchCornerSlot, to value: Double) {", in: liveSrc)
            expectEqual(dragBody.isEmpty, false, "圆角契约: 切得出 NotchCornerLive.drag")
            expectEqual(dragBody.contains("AppSettings") || dragBody.contains("settings."), false, "圆角契约: 拖动中的一格不碰 AppSettings")
            expectEqual(liveSrc.contains("if settings.notchCornerRadius != collapsed { settings.notchCornerRadius = collapsed }")
                        && liveSrc.contains("if settings.notchExpandedCornerRadius != expanded { settings.notchExpandedCornerRadius = expanded }"), true,
                        "圆角契约: 松手按正在拖的那一态写回 AppSettings(带相等守卫)")
            expectEqual(liveSrc.contains("settings.$notchCornerRadius.removeDuplicates().sink")
                        && liveSrc.contains("settings.$notchExpandedCornerRadius.removeDuplicates().sink"), true,
                        "圆角契约: NotchCornerLive 跟着 AppSettings 从别处来的改动走")
            // 只有画外形的那几层观察 NotchCornerLive:拖动时不重算整张卡片。
            let observesLive = "@ObservedObject private var live = NotchCornerLive.shared"
            expectEqual(liveSrc.contains(observesLive) && v.contains(observesLive) && reveal.contains(observesLive), true,
                        "圆角契约: 纯色底 / 虚线框、卡片自裁、出场裁剪三处各自观察 NotchCornerLive")
            expectEqual(ctrlSrc.contains("CornerRadius"), false, "圆角契约: 真窗口控制器不镜像圆角(镜像的话每一格都重算整张卡片)")
            // 调「展开圆角」时(按着滑杆,或指针停在那一行上)预览摆成展开态,移开交还给指针 / 浮层。
            expectEqual(stageSrc.contains("var isExpanded: Bool { cornerFocus.map { $0 == .expanded } ?? pointerExpanded }")
                        && stageSrc.contains("NotchCornerLive.shared.focusPublisher")
                        && liveSrc.contains("Publishers.CombineLatest3($adjusting, $hovered, $pinned).map { $0 ?? $1 ?? $2 }"), true,
                        "圆角契约: 正拖着或指针停在哪一态那一行上,预览就摆成哪一态(拖着的优先,深链钉住的最后)")
            expectEqual(stageSrc.contains(".onHover { inside in corners.hover(slot, inside: inside) }"), true,
                        "圆角契约: 圆角两行都报指针进出")
            expectEqual(liveSrc.contains("} else if hovered == slot {"), true, "圆角契约: 指针离开一行只清自己,不清相邻那一行先报的「进」")
            let designSrc = (try? String(contentsOf: uiDir.deletingLastPathComponent().appendingPathComponent("Settings/SettingsDesignSystem.swift"),
                                         encoding: .utf8)) ?? ""
            expectEqual(designSrc.contains("), in: range, onEditingChanged: onEditingChanged)"), true,
                        "圆角契约: SteppedSlider 把按下 / 松手转出来")
            expectEqual(stageSrc.contains("NotchOutline.defaultRadiusSetting : NotchOutline.notchRadiusSetting")
                        && stageSrc.contains("settings[keyPath: stored] = value"), true,
                        "圆角契约: 菜单里能选回「默认」和「跟随刘海」")
            expectEqual(stageSrc.contains("settings.notchCornerRadius = AppSettings.defaultNotchCornerRadius")
                        && stageSrc.contains("settings.notchExpandedCornerRadius = AppSettings.defaultNotchExpandedCornerRadius"), true,
                        "圆角契约: 「恢复默认」把两个圆角也恢复成默认")
            expectEqual(v.contains("NotchHangingShape(bottomCornerRadius: 20)") || reveal.contains("NotchHangingShape(bottomCornerRadius: 20)")
                        || stageSrc.contains("NotchHangingShape(bottomCornerRadius: 20)"), false,
                        "外轮廓契约: 卡片不再有写死 20pt 圆角的那一份")
            // 没放歌时预览跟真窗口画同一套(空闲面板):有没有曲目只有一个判据。
            expectEqual(stageSrc.contains("var hasTrack: Bool { true }"), false, "预览契约: 有没有曲目不写死成 true")
            expectEqual(stageSrc.contains("NotchLyricsWindowController.trackPresent(title: title, artist: artist, isAdBreak: isAd)")
                        && ctrlSrc.contains("Self.trackPresent(title: title, artist: artist, isAdBreak: isAd)"), true,
                        "预览契约: 预览和真窗口按同一个判据、同一组输入判断有没有曲目")
            // 收听里程碑:灵动岛自己撑开报喜的接线。
            let centerSrc = src("ListenMilestoneCenter.swift")
            expectEqual(ctrlSrc.contains("let next = expandedByUser || alertHold || milestoneHold")
                        && ctrlSrc.contains("ListenMilestoneCenter.shared.$current.removeDuplicates().sink")
                        && ctrlSrc.contains("subscriptions.removeAll()"), true,
                        "里程碑契约: 控制器镜像报喜、撑开卡片,收尾取消订阅")
            expectEqual(ctrlSrc.contains("geo.notchHeight + NotchMetrics.milestonePanelHeight + NotchMetrics.milestoneConfettiReach,"), true,
                        "里程碑契约: 窗口高度兜得住报喜卡片和它下沿落出去的碎屑")
            let confettiSrc = src("NotchMilestonePanel.swift")
            expectEqual(confettiSrc.contains("dy: .random(in: NotchMetrics.milestoneConfettiDrop)")
                        && confettiSrc.contains("dx: .random(in: max(-60, -x)...min(60, max(0, cardWidth - size - x)))"), true,
                        "里程碑契约: 碎屑落多远跟窗口留的地方同一个常量,横向落点不出卡片")
            expectEqual(v.contains("hasMilestone: milestone != nil,"), true,
                        "里程碑契约: 报喜状态交给 NotchCardLayout,卡片高度换成报喜面板那一档(数值见「卡片布局」)")
            expectEqual(stageSrc.contains("var milestone: ListenMilestone? { nil }"), true, "里程碑契约: 预览不报里程碑")
            expectEqual(centerSrc.contains("settings.notchOverlayEnabled && settings.notchListenMilestones")
                        && centerSrc.contains("isAdBreak: playback.isCurrentTrackAdBreak,")
                        && centerSrc.contains("guard let stats = ListeningStatsHub.shared.nowPlayingSource else { return }")
                        && !centerSrc.contains("ListeningStatsHub.shared.source")
                        && centerSrc.contains("CombineLatest3(playback.$title, playback.$artist, ListeningStatsHub.shared.$nowPlayingIsSpoken)"), true,
                        "里程碑契约: 灵动岛开着、开关开着、有统计来源(Last.fm 或 ListenBrainz 连着)、不在广告里、放的不是有声内容才报")
            expectEqual(centerSrc.contains("NotchLyricsWindowController.shared"), false,
                        "里程碑契约: 里程碑中心不碰灵动岛控制器的 .shared(碰一下就会建窗口)")
            expectEqual(centerSrc.contains("surfaceVisible: surfaces.values.contains(where: { $0() })) {")
                        && ctrlSrc.contains("ListenMilestoneCenter.shared.registerSurface(self) { [weak self] in self?.canShowMilestone ?? false }")
                        && ctrlSrc.contains("ListenMilestoneCenter.shared.unregisterSurface(self)"), true,
                        "里程碑契约: 哪个实例都不在屏(全屏时隐藏、锁屏、熄屏)时不判、不记账,这一档留着以后报")
            let holdBody = sourceBody("private func hold(title: String, artist: String, rechecks: Int)", in: centerSrc)
            expectEqual(sourceHas(holdBody, "guard heldObserver == nil else { return }")
                        && sourceHas(holdBody, "playback.$isPlayingSmoothed.dropFirst().filter { $0 }")
                        && sourceHas(holdBody, "playback.$isCurrentTrackAdBreak.dropFirst().filter { !$0 }")
                        && !centerSrc.contains("Timer"), true,
                        "里程碑契约: 到点时没在放 / 在放广告 / 不在屏就留着,等通知再判,不轮询、不反复重订")
            expectEqual(sourceHas(sourceBody("private func trackChanged(title: String, artist: String)", in: centerSrc), "checkTask?.cancel() dropHeld()"), true,
                        "里程碑契约: 换歌就不再等")
            expectEqual(sourceCount(ctrlSrc, "ListenMilestoneCenter.shared.surfaceDidReturn()"), 3,
                        "里程碑契约: 窗口上屏 / 从刘海里长回来、重新看得见、隐藏中途作废,三处都叫一声")
            let evaluateBody = sourceBody("private func evaluate(title: String, artist: String, rechecks: Int)", in: centerSrc)
            if let shown = evaluateBody.range(of: "show(ListenMilestone(kind: .track"), let recorded = evaluateBody.range(of: "ledger.recordTrack(") {
                expectEqual(shown.lowerBound < recorded.lowerBound, true, "里程碑契约: 先显示再记账")
            } else {
                expectEqual(true, false, "里程碑契约: evaluate 里找不到显示 / 记账")
            }
            // 05 章审计修复的接线(04 章悬浮歌词同类问题的对照修法)。
            let notchView = notchCardSource(src)
            expectEqual(notchView.contains("var lyricsClockRunning: Bool { isPlayingNow && !(anchor?.isFrozen ?? false) }")
                        && notchView.contains("paused: !playback.lyricsClockRunning || playback.currentLineFillSettled || !layerActive,")
                        && notchView.contains("isPlaying: playback.lyricsClockRunning, isVisible: layerActive,")
                        && notchView.contains("rate: playback.playbackRate,"), true,
                        "图层主行契约: 暂停通知先到、锚点已冻时也停表;倍速按速率排")
            expectEqual(notchView.contains("if !playback.isPlayingNow {\n                    Text(adRemainingText(total: clock.durationMs, position: clock.positionMs))"), true,
                        "广告倒计时契约: Kaset 广告暂停时停在取样那一刻,不按墙钟往下走")
            expectEqual(notchView.components(separatedBy: "NoLyricsStatusText.text(hasPlainLyrics: playback.hasPlainLyrics, usesTranscript: playback.currentTrackUsesTranscript, aligning: playback.isAligningTranscript)").count - 1, 2,
                        "占位文字契约: 只有纯文本歌词、没有文字稿时说的话同悬浮歌词")
            expectEqual(ctrlSrc.contains("let shrinking = frame.width < window.frame.width - 0.5")
                        && ctrlSrc.contains("DispatchQueue.main.asyncAfter(deadline: .now() + Self.windowShrinkDelay, execute: work)"), true,
                        "几何契约: 窗口变窄等卡片的弹簧收完再缩,卡片两侧不被窗口切成直边")
            expectEqual(sourceHas(ctrlSrc, "FullScreenSpaceMonitor.shared.$fullScreenDisplays\n            .removeDuplicates()\n            .dropFirst()"), true,
                        "几何契约: 进出全屏 Space 重算几何,无刘海屏的黑条不停在全屏里算出的兜底高度")
            expectEqual(ctrlSrc.contains("let fromCollapsed = hide && isCollapsed"), true,
                        "收起契约: 暂停着已经收起时打开「暂停时隐藏」,从收起态直接缩进刘海,不先撑开")
            expectEqual(stageSrc.contains("if gone, case .hotspot = popoverAnchor, popover != nil { popover = nil }")
                        && stageSrc.contains("return (spot, min(index, spot.rects.count - 1))"), true,
                        "编辑台浮层契约: 点开它的区域没了就收掉浮层,矩形少了挂到最后一个,不留空壳")
            expectEqual(sourceHas(stageSrc, "if case .hotspot = popoverAnchor, popover != nil, adjustingThumb == nil {\nchrome.setExpandedFromPreview(false)"), true,
                        "编辑台浮层契约: 从卡片浮层直接点工具栏,先放掉卡片浮层钉住的展开")
            expectEqual(src("NotchEditorialPanel.swift").contains("AppSettings.shared.$notchHideDuringScreenCapture"), true,
                        "浮框契约: 浮框开着时改「截屏时隐藏」当场生效")
            let panelSrc = src("NotchMilestonePanel.swift")
            expectEqual(sourceHas(panelSrc, ".allowsHitTesting(false)\n        .accessibilityHidden(true)")
                        && rootSrc.contains("NotchMilestoneConfetti(milestone: controller.milestone"), true,
                        "里程碑契约: 碎屑挂在裁剪外面、不吃点击")
            let portabilitySrc = (try? String(contentsOf: uiDir.deletingLastPathComponent()
                .appendingPathComponent("Settings/ConfigPortability.swift"), encoding: .utf8)) ?? ""
            expectEqual(portabilitySrc.contains("\"np:listenMilestoneLedger\","), true,
                        "里程碑契约: 报喜记账是机器本地状态,不随配置导出")
            // 换歌翻牌:掉歌名的接线与卡片高度;左耳的翻牌连广告时的喇叭一起画。
            expectEqual(v.contains("hasTrackDrop: trackDrop != nil,"), true,
                        "换歌翻牌契约: 关着歌词行时卡片为掉出来的歌名(或瞬态横幅)多长一截")
            expectEqual(stageSrc.contains("var trackDrop: NotchTrackDrop? { nil }"), true, "换歌翻牌契约: 预览不掉歌名")
            expectEqual(ctrlSrc.contains("&& AppSettings.shared.notchShowsTrackDrop")
                        && ctrlSrc.contains("!isCollapsed && !isExpanded && milestone == nil && !alertHold")
                        && ctrlSrc.contains("subscriptions.removeAll()"), true,
                        "换歌翻牌契约: 开关开着、卡片看得见、不在收起 / 展开 / 报喜 / 提醒里才掉,收尾取消订阅")
            expectEqual(v.contains("NotchCardLayerActive(active: !expanded && shownTrackDrop == nil"), true,
                        "换歌翻牌契约: 开着歌词行时歌名盖上来,稳态那份歌词行让开")
            expectEqual(v.contains("flippingEarArtwork(alignment: .leading, showsAdIcon: controller.isAdBreakNow)"), true,
                        "换歌翻牌契约: 左耳的翻牌连广告时的喇叭一起画(广告结束才能翻成封面)")
            expectEqual(v.contains("} else if leftModule == .artwork {\n")
                        && sourceHas(v, "case .artwork:\n            flippingEarArtwork(alignment: alignment, showsAdIcon: false)")
                        && !v.contains("notchShowsTrackDrop"), true,
                        "换歌翻牌契约: 耳朵里的封面一直走翻牌,「换歌时显示歌名」只管歌名条")
            let dropSrc = src("NotchTrackChangeViews.swift")
            expectEqual(v.contains("titleFont: playback.mainFont, artistFont: playback.mainDetailFont")
                        && dropSrc.contains(".font(titleFont)") && dropSrc.contains(".font(artistFont)")
                        && v.contains("font: .system(size: 12, weight: .semibold), restingOpacity: 0.9")
                        && v.contains("font: .system(size: 10, weight: .medium), restingOpacity: 0.6"), true,
                        "换歌提示沿用正文字号，展开左上角单独使用 12pt 歌名和 10pt 歌手")
            expectEqual(dropSrc.contains("Image(systemName: \"music.note\")")
                        && dropSrc.contains(".foregroundStyle(.white.opacity(0.96))")
                        && sourceHas(dropSrc, "if showsScrim {\n scrim.modifier(NotchTrackDropReveal(progress: progress, travel: 0))")
                        && v.contains("showsScrim: activeCardStyle != .frostedGlass")
                        && dropSrc.contains(".shadow(color: .black.opacity("), true,
                        "换歌翻牌契约: 玻璃上歌名只留字影，封面上的暗晕随歌名淡入淡出")
            expectEqual(sourceHas(rootSrc, "if controller.trackDrop != nil {\n            return NotchTrackDropStrip.revealAnimation")
                        && sourceHas(rootSrc, "if wasDropping {\n            return NotchTrackDropStrip.retractAnimation")
                        && rootSrc.contains(".onChange(of: controller.trackDrop != nil) { _, dropping in wasDropping = dropping }")
                        && dropSrc.contains(".animation(animated ? (drop == nil ? Self.retractAnimation : Self.revealAnimation)")
                        && dropSrc.contains(".modifier(NotchTrackDropReveal(progress: progress, travel: animated ? height : 0))"), true,
                        "换歌翻牌契约: 歌名条和卡片高度走同一对弹簧,字的位置只看条子拉开多少")
            expectEqual(ctrlSrc.contains("NotchTrackDropRules.replaced(showing: trackDrop, cleared: clearedTrackDrop?.drop,")
                        && ctrlSrc.contains("clearedTrackDrop = (shown, Date())")
                        && dropSrc.contains("NotchTrackDropRoll(drop: drop ?? lastShown, travel: height, animated: animated)"), true,
                        "换歌翻牌契约: 收回时接着画刚才那条;停着时换歌,新的把旧的推出去")
            expectEqual(sourceHas(ctrlSrc, "if showsLyrics {\n            let untilLyrics = secondsUntilLyrics()\n            guard let lyricsHold = NotchTrackDropRules.hold(secondsUntilLyrics: untilLyrics) else {")
                        && ctrlSrc.contains("try? await Task.sleep(for: .seconds(hold))")
                        && !ctrlSrc.contains("Task.sleep(for: NotchTrackDropRules.holdDuration)")
                        && sourceHas(ctrlSrc, "PlaybackCoordinator.shared.$notchLyrics\n            .map { $0.compactLine != nil }")
                        && ctrlSrc.contains("guard showsLyrics, let shown = trackDrop else { return }"), true,
                        "换歌翻牌契约: 开着歌词行时歌名停到第一句之前、马上开唱不掉,歌词行出现一句就收(05 章决策 72)")
            expectEqual(v.contains(".foregroundStyle(bubbleTextColor)")
                        && v.contains("return LocalPlaybackSource.contrastRatio(lum, 0) >= 4.5 ? tint : .white"), true,
                        "悬浮文案气泡契约: 强调色在黑底上对比度不够时字改用白(05 章决策 74)")
            expectEqual(sourceHas(dropSrc, "Text(Image(systemName: \"music.note\"))\n .font(.system(size: noteSize, weight: .medium))")
                        && v.contains("noteSize: controller.textMetrics.trackNoteSize")
                        && dropSrc.contains("trigger: drop?.replacing == nil ? -1 : drop?.id ?? -1"), true,
                        "换歌翻牌契约: 音符随歌名字号等比缩放，包在 Text 里一起收，关键帧只在推出旧行时跑")
            expectEqual(sourceHas(ctrlSrc, ".debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)\n        .sink { [weak self] title, artist, isAd, isWaiting in"), true,
                        "换歌翻牌契约: 掉歌名前的去抖挂主队列,菜单栏菜单开着时也照常走")
            expectEqual(v.contains("playback.notchCardStyle == .coverArt ? (playback.vividAccent ?? .white) : .white"), true,
                        "换歌翻牌契约: 音符只在「跟随封面」风格下取封面色,其余风格白")
            let coordinatorSrc = (try? String(contentsOf: uiDir.deletingLastPathComponent()
                .appendingPathComponent("PlaybackCoordinator.swift"), encoding: .utf8)) ?? ""
            let playbackSrc = (try? String(contentsOf: uiDir.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("LyrimuseCore/Local/LocalPlaybackSource.swift"), encoding: .utf8)) ?? ""
            expectEqual(ctrlSrc.contains("PlaybackCoordinator.shared.$isWaitingToPlay")
                        && ctrlSrc.contains("trackDropTracker.observe(title: title, artist: artist, isAdBreak: isAdBreak,")
                        && coordinatorSrc.contains("s.$isWaitingToPlay.assign(to: \\.isWaitingToPlay, on: self),")
                        && playbackSrc.contains("let newIsWaitingToPlay = snapshot.isWaitingToPlay == true")
                        && playbackSrc.contains("if isWaitingToPlay { isWaitingToPlay = false }"), true,
                        "换歌翻牌契约: 声音还没走起来时先不判(播放源发布、协调器转出、控制器接进判定),停播清掉")
            expectEqual(ctrlSrc.contains("PlaybackCoordinator.shared.$artworkImage.dropFirst().map { _ in () }")
                        && ctrlSrc.contains("PlaybackCoordinator.shared.$highResArtworkImage.dropFirst().compactMap { $0 }")
                        && ctrlSrc.contains(".sink { [weak self] _ in self?.trackIdentityChanged() }")
                        && ctrlSrc.contains(".sink { [weak self] in self?.artworkArrived() }")
                        && ctrlSrc.contains("revealGate.decided(key: key, wantsDrop: wantsDrop, now: now)")
                        && ctrlSrc.contains("if revealedTrackKey != reveal.key { revealedTrackKey = reveal.key }")
                        && ctrlSrc.contains("func revealsTrack(_ key: String) -> Bool { revealedTrackKey == key }")
                        && ctrlSrc.contains("subscriptions.removeAll()"), true,
                        "换歌翻牌契约: 揭晓接线(歌名一变当封面没到、封面到了、去抖后的判定),收尾取消订阅")
            expectEqual(stageSrc.contains("func revealsTrack(_ key: String) -> Bool { true }"), true,
                        "换歌翻牌契约: 预览不等揭晓")
            expectEqual(v.contains("isRevealed: controller.revealsTrack(NotchTrackDropRules.key(")
                        && dropSrc.contains("if new.isRevealed { planner.reveal() }"), true,
                        "换歌翻牌契约: 耳朵里的封面按揭晓翻")
        }

        // 自动跳过:只在页面确认能跳时按,一条广告最多两次,跳过了 / 缺权限就不再试。
        expectEqual(YouTubeMusicAdAutoSkip.shouldAttempt(enabled: true, state: .ready, attempts: 0, stopped: false), true, "自动跳过: 开着 + 能跳 = 按")
        expectEqual(YouTubeMusicAdAutoSkip.shouldAttempt(enabled: false, state: .ready, attempts: 0, stopped: false), false, "自动跳过: 关着不按")
        expectEqual(YouTubeMusicAdAutoSkip.shouldAttempt(enabled: true, state: .after(seconds: 3), attempts: 0, stopped: false), false,
                    "自动跳过: 倒计时期间不按(按了也只是「还不能跳过」)")
        expectEqual(YouTubeMusicAdAutoSkip.shouldAttempt(enabled: true, state: .never, attempts: 0, stopped: false), false, "自动跳过: 不可跳过的广告不按")
        expectEqual(YouTubeMusicAdAutoSkip.shouldAttempt(enabled: true, state: nil, attempts: 0, stopped: false), false, "自动跳过: 门槛没跑成不按")
        expectEqual(YouTubeMusicAdAutoSkip.shouldAttempt(enabled: true, state: .notInAd, attempts: 0, stopped: false), false, "自动跳过: 广告已结束不按")
        expectEqual(YouTubeMusicAdAutoSkip.shouldAttempt(enabled: true, state: .ready, attempts: YouTubeMusicAdAutoSkip.maxAttemptsPerAd - 1, stopped: false), true,
                    "自动跳过: 第一次没成还能再试一次")
        expectEqual(YouTubeMusicAdAutoSkip.shouldAttempt(enabled: true, state: .ready, attempts: YouTubeMusicAdAutoSkip.maxAttemptsPerAd, stopped: false), false,
                    "自动跳过: 一条广告按满次数就停(不对按不动的页面反复发 AppleEvent)")
        expectEqual(YouTubeMusicAdAutoSkip.shouldAttempt(enabled: true, state: .ready, attempts: 0, stopped: true), false, "自动跳过: 判定不必再试就不按")
        expectEqual(YouTubeMusicAdAutoSkip.stopsRetrying(after: .skipped), true, "自动跳过: 跳过了就不再试")
        expectEqual(YouTubeMusicAdAutoSkip.stopsRetrying(after: .needsAccessibility), true, "自动跳过: 缺辅助功能权限再按也一样,不再试")
        expectEqual(YouTubeMusicAdAutoSkip.stopsRetrying(after: .clickedNoEffect), false, "自动跳过: 按了没生效可以再试")
        expectEqual(YouTubeMusicAdAutoSkip.stopsRetrying(after: .tabNotFrontmost), false, "自动跳过: 标签页不在前面,用户切过去之后还能再试")
        expectEqual(YouTubeMusicAdAutoSkip.stopsRetrying(after: nil), false, "自动跳过: 脚本没跑成可以再试")
        expectEqual(YouTubeMusicAdAutoSkip.feedback(for: .skipped, alreadyPromptedAccessibility: false), .skipped, "自动跳过反馈: 跳过了要说一声")
        expectEqual(YouTubeMusicAdAutoSkip.feedback(for: .needsAccessibility, alreadyPromptedAccessibility: false), .needsAccessibility,
                    "自动跳过反馈: 第一次缺权限提示授权")
        expectEqual(YouTubeMusicAdAutoSkip.feedback(for: .needsAccessibility, alreadyPromptedAccessibility: true), .none,
                    "自动跳过反馈: 缺权限每段运行只提示一次,不每条广告弹一次框")
        expectEqual(YouTubeMusicAdAutoSkip.feedback(for: .clickedNoEffect, alreadyPromptedAccessibility: false), .none, "自动跳过反馈: 没按成不打扰")
        expectEqual(YouTubeMusicAdAutoSkip.feedback(for: .tabNotFrontmost, alreadyPromptedAccessibility: false), .none,
                    "自动跳过反馈: 标签页不在前面不打扰(手动那颗键才提示切过去)")
        expectEqual(YouTubeMusicAdAutoSkip.feedback(for: .notYetSkippable(secondsUntilSkippable: 2), alreadyPromptedAccessibility: false), .none,
                    "自动跳过反馈: 还不能跳不打扰")

        expectEqual(YouTubeMusicAdSkipper.isKnownNonBrowser(reportedBundleID: "com.spotify.client"), true,
                    "门槛: Spotify 桌面版的广告不是浏览器,轮询收手")
        expectEqual(YouTubeMusicAdSkipper.isKnownNonBrowser(reportedBundleID: "com.apple.Safari"), false, "门槛: Safari 照常探")
        expectEqual(YouTubeMusicAdSkipper.isKnownNonBrowser(reportedBundleID: "com.brave.Browser"), false, "门槛: Brave 照常探")
        expectEqual(YouTubeMusicAdSkipper.isKnownNonBrowser(reportedBundleID: nil), false,
                    "门槛: 还没解析到播放器不算(广告刚开始那一拍),下一拍可能就是浏览器")
        expectEqual(YouTubeMusicAdSkipper.isKnownNonBrowser(reportedBundleID: ""), false, "门槛: 空串同上")

        // 后台标签页:临时切过去按、按完切回;用户正在看的那扇窗口不切。
        expectEqual(BrowserTabFocus.parse("ALREADY"), .alreadyCurrent, "切标签页: 本来就是当前页")
        expectEqual(BrowserTabFocus.parse("FRONTWINDOW\n"), .frontWindow, "切标签页: 用户正在看的窗口")
        expectEqual(BrowserTabFocus.parse("NOTFOUND"), .notFound, "切标签页: 没有标签页在放广告")
        expectEqual(BrowserTabFocus.parse("SWITCHED|4127|2|5"), .switched(windowID: "4127", previousIndex: 2, tabIndex: 5), "切标签页: 切过去了,记下怎么切回")
        expectEqual(BrowserTabFocus.parse("SWITCHED|x|y|5"), nil, "切标签页: 字段坏了不当成切过去(不然会拿垃圾值去切回)")
        expectEqual(BrowserTabFocus.parse("SWITCHED|A1B2-C3|2|5"), .switched(windowID: "A1B2-C3", previousIndex: 2, tabIndex: 5),
                    "切标签页: Arc 的窗口 id 是文本,照样认")
        expectEqual(BrowserTabFocus.parse("garbage"), nil, "切标签页: 看不懂的返回是 nil")
        expectEqual(BrowserTabFocus.adTabJS.contains("\"") || BrowserTabFocus.adTabJS.contains("\\"), false,
                    "切标签页: JS 里没有双引号 / 反斜杠")
        let skipperSrc = (try? String(contentsOfFile: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("LyrimuseCore/Local/YouTubeMusicAdSkipper.swift").path, encoding: .utf8)) ?? ""
        expectEqual(skipperSrc.contains("let avoidFront = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == host"), true,
                    "切标签页: 「用户正在用这个浏览器」按前台 App 判")
        if let a = skipperSrc.range(of: "press = pressAfterFocus(browserBundleID: host, pid: pid)"),
           let b = skipperSrc.range(of: "BrowserTabFocus.restore(bundleID: host"),
           let c = skipperSrc.range(of: "Thread.sleep(forTimeInterval: verifyDelay)") {
            expectEqual(a.lowerBound < b.lowerBound && b.lowerBound < c.lowerBound, true,
                        "切标签页: 按完立刻切回,不等复核那 0.8s(用户看到的闪动越短越好)")
        } else {
            expectEqual(true, false, "切标签页: skip 里找不到切过去 / 切回 / 复核三处(改名了?)")
        }
        expectEqual(YouTubeMusicAdSkipper.fastStartDelay * Double(YouTubeMusicAdSkipper.fastStartRounds) < YouTubeMusicAdProbe.adRefreshInterval, true,
                    "门槛节奏: 整个快探窗口要短于一个心跳,否则等于把心跳改快了")
        expectEqual(YouTubeMusicAdSkipper.gateRetryDelay(after: .after(seconds: 5), round: 0), 5.4,
                    "门槛节奏: 读到倒计时就精确等到点,不受快探窗口影响")
        expectEqual(YouTubeMusicAdSkipper.gateMaxRounds >= 6, true, "门槛节奏: 轮数上限够覆盖一整条插播")
        expectEqual(AccessibilitySkipPress.matchesSkipTitle("播放"), false, "AX 认键(标题兜底): 无关标题不命中")
        expectEqual(YouTubeMusicAdSkipper.verifyDelay >= 0.3 && YouTubeMusicAdSkipper.verifyDelay <= 2, true, "跳过广告复核: 等待时长在 0.3～2s 之间")
        expectEqual(YouTubeMusicAdSkipper.parseClick("SKIPPABLE|BUTTON.ytp-ad-skip-button-modern|赞助商广告 1/2 ·|8"),
                    .skippable(desc: "BUTTON.ytp-ad-skip-button-modern", badge: "赞助商广告 1/2 ·", videoTime: 8),
                    "跳过广告 parseClick: SKIPPABLE 四段")
        expectEqual(YouTubeMusicAdSkipper.parseClick("SKIPPABLE|x"), nil, "跳过广告 parseClick: SKIPPABLE 段数不够给 nil")
        expectEqual(YouTubeMusicAdSkipper.parseClick("SKIPPED|BUTTON.x|b|8"), nil, "跳过广告 parseClick: 旧版 SKIPPED 形状不再认")
        expectEqual(YouTubeMusicAdSkipper.parseClick("NOTYET|3"), .notYet(seconds: 3), "跳过广告 parseClick: NOTYET 带秒数")
        expectEqual(YouTubeMusicAdSkipper.parseClick("\"NOTYET|\"\n"), .notYet(seconds: nil), "跳过广告 parseClick: 带引号带换行也能解,没有秒数是 nil")
        expectEqual(YouTubeMusicAdSkipper.parseClick("NOTFOUND"), .notFound, "跳过广告 parseClick: NOTFOUND")
        expectEqual(YouTubeMusicAdSkipper.parseClick("garbage"), nil, "跳过广告 parseClick: 不认识的形状给 nil(不猜)")
        expectEqual(YouTubeMusicAdSkipper.parseClick(""), nil, "跳过广告 parseClick: 空串给 nil")
        expectEqual(YouTubeMusicAdSkipper.parseVerify("STILL|赞助商广告 2/2 ·|0"), .still(badge: "赞助商广告 2/2 ·", videoTime: 0), "跳过广告 parseVerify: STILL 三段")
        expectEqual(YouTubeMusicAdSkipper.parseVerify("CLEAR"), .clear, "跳过广告 parseVerify: CLEAR")
        expectEqual(YouTubeMusicAdSkipper.parseVerify("NOTFOUND"), .notFound, "跳过广告 parseVerify: NOTFOUND")
        expectEqual(YouTubeMusicAdSkipper.parseVerify("STILL"), nil, "跳过广告 parseVerify: STILL 缺段给 nil")
        // 「广告走了没」判据:离开广告态算走了;仍在广告态但徽章翻页 / 视频时间倒回也算(插播里的下一条接上了)。
        let clicked = YouTubeMusicAdSkipper.ClickResult.skippable(desc: "b", badge: "赞助商广告 1/2 ·", videoTime: 9)
        expectEqual(YouTubeMusicAdSkipper.adAdvanced(afterClick: clicked, verify: .clear), true, "跳过广告判据: 离开广告态 = 走了")
        expectEqual(YouTubeMusicAdSkipper.adAdvanced(afterClick: clicked, verify: .notFound), true, "跳过广告判据: 播放器没了也算走了")
        expectEqual(YouTubeMusicAdSkipper.adAdvanced(afterClick: clicked, verify: .still(badge: "赞助商广告 1/2 ·", videoTime: 10)), false,
                    "跳过广告判据: 同一条广告继续走 = 没生效")
        expectEqual(YouTubeMusicAdSkipper.adAdvanced(afterClick: clicked, verify: .still(badge: "赞助商广告 2/2 ·", videoTime: 10)), true,
                    "跳过广告判据: 徽章 1/2 → 2/2 = 跳到下一条了")
        expectEqual(YouTubeMusicAdSkipper.adAdvanced(afterClick: clicked, verify: .still(badge: "赞助商广告 1/2 ·", videoTime: 0)), false,
                    "跳过广告判据: 同一条广告视频时间倒回 0 = 被重放,不算跳过(第五版 seek 真机坐实)")
        expectEqual(YouTubeMusicAdSkipper.adAdvanced(afterClick: clicked, verify: .still(badge: "", videoTime: -1)), false,
                    "跳过广告判据: 徽章为空时只认离开广告态")
        expectEqual(YouTubeMusicAdSkipper.adAdvanced(afterClick: .notFound, verify: .still(badge: "x", videoTime: 0)), false,
                    "跳过广告判据: 没点到就谈不上生效")
        // isYouTubeMusicAd 只读探针缓存:没探过的曲目身份一定是 false —— Spotify 的广告走的就是这一条,键不出现。
        expectEqual(YouTubeMusicAdSkipper.isYouTubeMusicAd(artist: "selftest-artist-\(UUID().uuidString)", title: "selftest"), false,
                    "跳过广告: 没有探针判定的曲目不算 YT Music 广告")

        let ui = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        let view = notchCardSource { (try? String(contentsOfFile: ui.appendingPathComponent($0).path, encoding: .utf8)) ?? "" }
        let stage = notchStageSource { (try? String(contentsOfFile: ui.appendingPathComponent($0).path, encoding: .utf8)) ?? "" }
        let center = (try? String(contentsOfFile: ui.appendingPathComponent("YouTubeMusicAdSkipCenter.swift").path,
                                  encoding: .utf8)) ?? ""
        expectEqual(view.isEmpty, false, "广告态契约: 读到 NotchLyricsView.swift")
        expectEqual(center.isEmpty, false, "广告态契约: 读到 YouTubeMusicAdSkipCenter.swift")
        expectEqual(view.contains("var isAdBreakNow: Bool { get }"), true, "广告态契约: NotchChromeSource 声明 isAdBreakNow")
        // 广告期间头部只剩快捷操作那排键:四项曲目字段被 trackInfoShowsTrackFields 挡掉,快捷操作不受它管。
        // 高度算术与渲染两侧都得读这个值,漏一侧就是留一截空白或裁掉半截。
        expectEqual(view.contains("var trackInfoShowsTrackFields: Bool { cardLayout.trackInfoShowsTrackFields }")
                    && view.contains("isAdBreak: isAdBreakNow,"), true,
                    "广告态契约: 头部四项曲目字段在广告期间不画")
        expectEqual(view.contains("expandedShowsQuickActions: expandedShowsQuickActions,"), true,
                    "广告态契约: 快捷操作不受广告态挡(广告期间头部照样画那四颗键)")
        expectEqual(view.contains("var expandedTrackInfoHeight: CGFloat { cardLayout.expandedTrackInfoHeight }"), true,
                    "广告态契约: 头部高度算术按广告态去掉四项曲目字段")
        expectEqual(view.contains("if controller.trackInfoShowsTrackFields, controller.expandedTrackInfoShowsArtwork"), true,
                    "广告态契约: 头部封面渲染读同一个判据")
        expectEqual(view.contains("if fields && controller.expandedTrackInfoShowsTitle"), true,
                    "广告态契约: 头部文字渲染读同一个判据")
        expectEqual(sourceHas(view, "if playback.isCurrentTrackAdBreak {\n adStatusColumn(showsRemaining: !expanded || !scrubberShowsAdRemaining)"), true,
                    "广告态契约: 歌词行在 lyricRowContent 这一层分流到 adStatusColumn")
        expectEqual(view.contains("showsLyricsOffsetControls: playback.showsLyricsOffsetControls && playback.offersLyricsTimeline"),
                    true, "广告态契约: 广告期间不画歌词校准控件(没有歌词可调的几种状态同一条规则,见 notch-card-state 组)")
        expectEqual(view.contains("YouTubeMusicAdSkipper.isYouTubeMusicAd(artist: artist, title: title)"), true,
                    "广告态契约: canSkipAd 读的是 YT Music 探针的强信号判定")
        expectEqual(view.contains("&& adSkipAvailable"), true,
                    "广告态契约: canSkipAd 还要过「页面此刻真的放出跳过键了」这道门槛(2026-09-11)")
        // 必须是 @Published。倒计时过完、键刚放出来的那一刻,广告态这一格没有任何别的东西在变
        // (「还剩 0:21」那截自己排了一张 TimelineView、只重画它自己),做成计算属性就永远不会被重估。
        expectEqual(view.contains("@Published private(set) var adSkipAvailable"), true,
                    "广告态契约: adSkipAvailable 是 @Published(计算属性不会在键放出来那一刻被重估)")
        expectEqual(center.contains("YouTubeMusicAdSkipper.probeSkippability(reportedBundleID: bundleID)"), true,
                    "广告态契约: 门槛走 Core 那份只读探测,不另拼一套")
        expectEqual(view.contains("YouTubeMusicAdSkipCenter.shared.$adSkipAvailable"), true,
                    "广告态契约: 灵动岛读 App 里唯一那份门槛结果(每块屏不再各跑一轮)")
        // 门槛轮询**必须**挂 chrome 的 isAdBreakNow、且只有真窗口登记(drivesAdSkipGate),不准挂回 playback 那条订阅 ——
        // 预览也会进广告态,让它登记的后果是设置页开着时,编辑台预览跟着真广告每 5 秒对用户的浏览器发一次 AppleScript
        // (真机日志坐实:每行打两遍)。这跟"预览不产生副作用"是同一条纪律。
        expectEqual(view.contains(".onChange(of: controller.isAdBreakNow) { _, on in playback.syncAdSkipGate(adBreak: drivesAdSkipGate && on) }"), true,
                    "广告态契约: 门槛轮询由 chrome 的 isAdBreakNow 驱动(广告开始起、结束停),只有真窗口登记")
        expectEqual(view.contains("self?.syncAdSkipGate"), false,
                    "广告态契约: 门槛轮询不准挂回 $isCurrentTrackAdBreak 订阅(预览会跟着对浏览器发 AppleScript)")
        expectEqual(view.contains(".onAppear { playback.syncAdSkipGate(adBreak: drivesAdSkipGate && controller.isAdBreakNow) }"), true,
                    "广告态契约: 窗口出现时已经在放广告也要起轮询(onChange 只认变化)")
        let root = (try? String(contentsOfFile: ui.appendingPathComponent("NotchWindowRoot.swift").path, encoding: .utf8)) ?? ""
        expectEqual(sourceHas(root, "drivesAdSkipGate: true") && !stage.contains("drivesAdSkipGate: true"), true,
                    "广告态契约: 只有真窗口替门槛轮询登记,编辑台预览不传")
        // 快捷操作那排的一次性提示:只有真窗口弹(预览弹了会烧掉标记),对准整排,弹之前再判一次,标记按机器记。
        let expandedSrc = (try? String(contentsOfFile: ui.appendingPathComponent("NotchLyricsView+Expanded.swift").path,
                                       encoding: .utf8)) ?? ""
        let tipSrc = (try? String(contentsOfFile: ui.appendingPathComponent("NotchQuickActions.swift").path, encoding: .utf8)) ?? ""
        let portability = (try? String(contentsOfFile: ui.deletingLastPathComponent()
            .appendingPathComponent("Settings/ConfigPortability.swift").path, encoding: .utf8)) ?? ""
        expectEqual(sourceHas(root, "offersQuickActionsTip: true") && !stage.contains("offersQuickActionsTip"), true,
                    "快捷操作提示契约: 只有真窗口弹,编辑台预览不传")
        let tipBody = sourceBody("private func runQuickActionsTip() async", in: expandedSrc)
        expectEqual(sourceHas(tipBody, "guard offersQuickActionsTip, controller.expandedShowsQuickActions, NotchQuickActionsTip.shouldOffer() else { return }")
                    && sourceHas(tipBody, "guard !Task.isCancelled, controller.isExpanded, hoveredQuickAction == nil,")
                    && sourceHas(tipBody, "NotchQuickActionsTip.markShown()")
                    && sourceHas(expandedSrc, ".task(id: controller.isExpanded) { await runQuickActionsTip() }")
                    && sourceHas(expandedSrc, ".transformAnchorPreference(key: QuickActionAnchorKey.self, value: .bounds) { $0[NotchQuickActionsTip.anchorKey] = $1 }")
                    && !sourceHas(expandedSrc, "{ [NotchQuickActionsTip.anchorKey: $0] }"), true,
                    "快捷操作提示契约: 展开满延迟、没指着某颗键、还该弹才弹并记下,对准整排")
        expectEqual(sourceHas(sourceBody("static func shouldOffer() -> Bool", in: tipSrc),
                              "AppSettings.shared.notchQuickSlots == .default")
                    && sourceHas(sourceBody("static func shouldOffer() -> Bool", in: tipSrc), "AppSettings.shared.hasCompletedOnboarding")
                    && sourceHas(portability, "NotchQuickActionsTip.shownKey,"), true,
                    "快捷操作提示契约: 自己排过的、引导没走完的不弹;标记不随配置搬家")
        expectEqual(view.contains(".onDisappear { playback.syncAdSkipGate(adBreak: false) }"), true,
                    "广告态契约: 窗口没了要撤掉需求,不然灵动岛关了轮询还在跑")
        expectEqual(view.contains("YouTubeMusicAdSkipCenter.shared.setNotchDemand(adSkipDemandID, active: adBreak)"), true,
                    "广告态契约: 灵动岛只是登记需求,轮询在 center")
        expectEqual(view.contains("private let adSkipDemandID = UUID()") && view.contains("let id = adSkipDemandID")
                    && !view.contains("setNotchDemand(ObjectIdentifier"), true,
                    "广告态契约: 需求按实例自带的 UUID 登记 / 注销,不按对象地址(deinit 异步注销时地址可能已被新实例复用)")
        // 轮询只在「广告中」且有人要结果时跑:自动跳过开着,或至少一扇真灵动岛在广告态。
        expectEqual(center.contains("let wanted = adBreak && (autoSkipEnabled || !notchDemand.isEmpty)"), true,
                    "广告态契约: 灵动岛关着、自动跳过也关着时一次 AppleEvent 都不发")
        expectEqual(sourceHas(center, "if !skipInFlight,\n           YouTubeMusicAdAutoSkip.shouldAttempt(enabled: autoSkipEnabled"), true,
                    "自动跳过契约: 门槛读数走 Core 判据,且不跟正在跑的那次叠")
        let appDelegate = (try? String(contentsOfFile: ui.deletingLastPathComponent().appendingPathComponent("AppDelegate.swift").path,
                                       encoding: .utf8)) ?? ""
        expectEqual(appDelegate.contains("_ = YouTubeMusicAdSkipCenter.shared"), true,
                    "自动跳过契约: 启动就建 center(灵动岛没开过自动跳过也要生效)")

        // 稳态下那枚「可跳过」提示(「这个按钮目前只在展开状态有;帮我在灵动岛歌词行
        // 那里也加一个…可以起到提示可以跳过的作用」)。三道门缺一条就会变成"同一件事说两遍"。
        expectEqual(view.contains("playback.canSkipAd && !controller.isExpanded && !controller.showsLyrics"), true,
                    "广告态契约: 稳态「可跳过」提示三道门都在(展开态、以及稳态歌词行已经有真键时都不画)")
        if let earStart = view.range(of: "private func adBreakEarIcon"),
           let earEnd = view.range(of: "private var showsAdSkipHint") {
            let ear = String(view[earStart.lowerBound ..< earEnd.lowerBound])
            let glyphs = sourceBody("struct NotchEarAdIconGlyphs: View {", in: view)
            expectEqual(sourceHas(ear, "NotchEarAdIconGlyphs(side: controller.adEarIconSize(hint: hint), hint: hint)")
                        && glyphs.contains("megaphone.fill"), true, "广告态契约: 左耳那枚喇叭还在(提示是加在它旁边,不是顶掉它)")
            expectEqual(glyphs.contains("forward.end.fill"), true,
                        "广告态契约: 提示用的是跟「跳过广告」键同一枚 forward.end.fill(同一件事不画两种)")
            expectEqual(ear.contains("accessibilityHidden(!hint)"), true,
                        "广告态契约: 带提示时这一组要念给读屏(稳态下它是唯一能知道「能跳」的地方)")
        } else {
            expectEqual(true, false, "广告态契约: 找不到 adBreakEarIcon / showsAdSkipHint(改名了?)")
        }
        expectEqual(center.contains("guard !skipInFlight else { return }"), true, "广告态契约: 跳过广告同一时刻只跑一份(手动与自动共用)")
        expectEqual(center.contains("case .needsAccessibility?:") && center.contains("AccessibilitySkipPress.promptForTrust(AccessibilityPermission.adSkipApps)"), true,
                    "广告态契约: 没有辅助功能权限时弹系统授权对话框")
        expectEqual(center.contains("case .tabNotFrontmost?:"), true, "广告态契约: 标签页不在前面有专门的提示")
        expectEqual(sourceCount(view, ".modifier(AdSkipBusy(busy: playback.skipAdInFlight))"), 2, "广告态契约: 跑着的时候键不接第二下(文字键、图标键两种都是)")
        expectEqual(!stage.contains("var isAdBreakNow: Bool { false }")
                    && stage.contains("if self.isAdBreakNow != isAd { self.isAdBreakNow = isAd }"), true,
                    "广告态契约: 预览 chrome 的 isAdBreakNow 跟真窗口同源(预览也画广告态)")
        // 玻璃在收起、停播和广告时都继续取背景，其他风格保留原来的黑底。
        expectEqual(sourceHas(view, "if activeCardStyle != .frostedGlass {\nColor.black\n.opacity(controller.isCollapsed ? 1 : 0)\nColor.black\n.animation(reduceMotion ? nil : .easeInOut(duration: 0.35)) {\n$0.opacity(isIdleNoTrack || controller.isAdBreakNow ? 1 : 0)\n}")
                    && !sourceHas(view, "value: isIdleNoTrack || controller.isAdBreakNow"), true,
                    "玻璃不盖黑底，其他风格在广告、空闲和收起时保留原来的遮罩")
        // 「恒显示」是定好的口径(任何广告都固定显示),不是忘了加条件 ——
        // 钉住它,免得以后有人看见"广告有缩略图时喇叭把图顶掉了"当成 bug 修回去。
        expectEqual(view.contains("} else if controller.isAdBreakNow {"), true,
                    "广告态契约: 左耳广告标识在广告期间恒显示,不看配置也不看原本有没有内容")
        expectEqual(view.contains("earShowsNothing"), false,
                    "广告态契约: 判空分支已随「恒显示」一起删干净,没留死代码")
        expectEqual(view.contains("adBreakEarIcon(alignment: .leading)"), true, "广告态契约: 左耳画的是广告标识")
        expectEqual(view.contains("Image(systemName: \"megaphone.fill\")"), true,
                    "广告态契约: 左耳与封面替代方块共用同一枚 megaphone.fill")
        // 状态行不画喇叭(左耳已经有一枚)。钉住它:
        // 左耳那枚是恒显示的,状态行再画一枚就是同一件事说两遍 —— 别当成"图标掉了"改回去。
        if let colStart = view.range(of: "private func adStatusColumn"),
           let colEnd = view.range(of: "private func adCountdown(") {
            let col = String(view[colStart.lowerBound ..< colEnd.lowerBound])
            expectEqual(col.contains("Image(systemName: \"megaphone"), false,
                        "广告态契约: 状态行不画喇叭(左耳那枚恒显示,这里再来一枚是重复)")
            expectEqual(col.contains("Text(L10n.t(\"广告中\"))"), true,
                        "广告态契约: 状态行仍以「广告中」开头")
        } else {
            expectEqual(true, false, "广告态契约: 找不到 adStatusColumn / adCountdown(改名了?)")
        }
        // 全 App 一共四个「当前曲目封面」位,广告期间都让位给同一枚喇叭。第四个(灵动岛展开
        // 头部 trackInfoArtwork)不在这里钉 —— 广告期间头部四项曲目字段一律不画
        // (`trackInfoShowsTrackFields`,上面已有断言),它是被那条覆盖的。
        expectEqual(view.contains("adBreakArtworkTile(side:"), true,
                    "广告态契约: 灵动岛歌词行末尾那枚封面在广告期间换成替代方块")
        expectEqual(sourceHas(view, "controller.isAdBreakNow\n || displayedArtworkImage != nil")
                    && view.contains("radioTalkStation?.image ?? playback.highResArtworkImage ?? playback.artworkImage"),
                    true, "广告态契约: 替代方块照样算「这一格占着位置」,别放行多余的布局动画(电台口白的台标也算)")
        let window = (try? String(contentsOfFile: ui.appendingPathComponent("LyricsWindowView.swift").path,
                                  encoding: .utf8)) ?? ""
        let panel = (try? String(contentsOfFile: ui.deletingLastPathComponent()
                                    .appendingPathComponent("MenuBar/MenuBarPanel.swift").path,
                                 encoding: .utf8)) ?? ""
        expectEqual(window.isEmpty, false, "广告态契约: 读到 LyricsWindowView.swift")
        expectEqual(panel.isEmpty, false, "广告态契约: 读到 MenuBarPanel.swift")
        expectEqual(window.contains("if playback.isCurrentTrackAdBreak {") && window.contains("megaphone.fill"),
                    true, "广告态契约: 歌词窗口封面卡在广告期间换成同一枚喇叭")
        expectEqual(panel.contains("if playback.isCurrentTrackAdBreak {") && panel.contains("megaphone.fill"),
                    true, "广告态契约: 菜单栏面板那枚封面在广告期间换成同一枚喇叭")
        // 广告计数「· 1/2」。
        // 钉两件:它排在「广告中」和倒计时**之间**(三段连起来才是一句话),以及拿不到时整段不画。
        expectEqual(sourceHas(view, "if showsSlot {\n adSlotText\n .font(playback.mainDetailFont)\n }\n if showsRemaining {\n adCountdown"), true,
                    "广告态契约: 计数排在「广告中」与倒计时之间")
        expectEqual(view.contains("if let slot = playback.currentAdSlot {"), true,
                    "广告态契约: 拿不到广告计数就整段不画,不编数字")
    }

    // ---- 音浪独占一只耳朵时的位置:非展开贴外缘,仅卡片顶在宽度下限(最小宽)时居中 ----
    //
    // 居中那组实测几何(截图逐列亮度):卡片 258 / 刘海 179 → earWidth = (258 − 179 − 20) / 2 = 29.5。
    // 音浪宽后来从 15 改到 16(条宽对齐整物理像素,见 EqualizerBars.barWidth),下面的
    // 推入量跟着从 2.25 变成 1.75 —— 公式没变,变的是代进去的那个宽度。
    // 那正是卡片顶在下限上的状态 —— 居中修的就是彼时 2.25pt 的偏心;宽度一放开,居中就成了
    // 「飘在中间」,一律贴外缘。
    do {
        // 这两个数住在 app target(NotchMetrics / EqualizerBars),selftest 够不着,所以这里
        // 抄一份**并在下面用源码契约钉住它们没被改** —— 只抄不钉的话,哪天常量动了这一组会
        // 悄悄变成在测一组不存在的几何。
        let barsWidth: CGFloat = 16      // EqualizerBars.width = 5×2.0 + 4×1.5
        let cardPadding: CGFloat = 10    // NotchMetrics.cardHorizontalPadding
        let earWidth: CGFloat = 29.5
        let shoulder = NotchOutline.shoulderRadius(notchHeight: 32)   // 卡片主体两侧各收的那一截,可视耳朵外沿跟着往里 4pt

        // 宽度下限(最小宽):保持居中,往里推 (earWidth − barsWidth − cardPadding + shoulder) / 2。
        let inset = B.soloEqualizerInset(
            earWidth: earWidth, barsWidth: barsWidth, cardPadding: cardPadding, shoulder: shoulder,
            expanded: false, atMinimumWidth: true)
        expectEqual(inset, 3.75, "音浪(最小宽): 实测那组几何要往里推 (29.5 − 16 − 10 + 4) / 2 = 3.75pt")
        expectEqual(B.soloEqualizerInset(earWidth: earWidth, barsWidth: barsWidth, cardPadding: cardPadding, shoulder: 0,
                                         expanded: false, atMinimumWidth: true), 1.75,
                    "音浪(最小宽): 不算肩膀会少推 2pt —— 音浪偏外(右耳即偏右)正是加肩膀后漏算的这一截")

        // 这条才是目的:推完之后音浪中心必须落在「刘海边沿 → 卡片外沿」正中。
        // 以耳朵容器左沿(= 刘海边沿)为原点。
        let leadingAfter = earWidth - barsWidth - inset
        let visibleCenter = (earWidth + cardPadding - shoulder) / 2
        expectEqual(leadingAfter + barsWidth / 2, visibleCenter,
                    "音浪(最小宽): 推完之后音浪中心 == 可视耳朵中心")

        // 反例哨兵:不能图省事把 alignment 换成 .center —— 那是居中于 earWidth,会偏**内**
        // cardPadding/2,比原来错得更多。这两条钉住"居中于容器"不是答案。
        let centerInContainer = (earWidth - barsWidth) / 2 + barsWidth / 2
        expectNotEqual(centerInContainer, visibleCenter,
                       "音浪(最小宽反例): 居中于 earWidth 不等于居中于可视耳朵")
        expectEqual(visibleCenter - centerInContainer, (cardPadding - shoulder) / 2,
                    "音浪(最小宽反例): 两者正好差 (cardHorizontalPadding − 肩膀) 的一半")

        // 窄耳朵兜底:装不下音浪 + 那半截边距时退回贴外缘,不许变成负 padding 把音浪推出卡片。
        expectEqual(B.soloEqualizerInset(earWidth: barsWidth + cardPadding - shoulder, barsWidth: barsWidth,
                                         cardPadding: cardPadding, shoulder: shoulder,
                                         expanded: false, atMinimumWidth: true), 0,
                    "音浪(最小宽): 刚好装下时不推")
        expectEqual(B.soloEqualizerInset(earWidth: 20, barsWidth: barsWidth,
                                         cardPadding: cardPadding, shoulder: shoulder,
                                         expanded: false, atMinimumWidth: true), 0,
                    "音浪(最小宽): 窄耳朵夹 0")

        // 比下限宽:一律贴外缘,不再居中 —— 同一组几何,顶不顶在下限给出不同答案。
        expectEqual(B.soloEqualizerInset(earWidth: earWidth, barsWidth: barsWidth,
                                         cardPadding: cardPadding, shoulder: shoulder,
                                         expanded: false, atMinimumWidth: false), 0,
                    "音浪(稳态): 不顶在下限就贴外缘 —— 居中只在最小宽那一档成立")
        expectEqual(B.soloEqualizerInset(earWidth: 60, barsWidth: barsWidth,
                                         cardPadding: cardPadding, shoulder: shoulder,
                                         expanded: false, atMinimumWidth: false), 0,
                    "音浪(稳态): 耳朵再宽也是贴外缘,不会越推越多")
        expectNotEqual(B.soloEqualizerInset(earWidth: earWidth, barsWidth: barsWidth,
                                            cardPadding: cardPadding, shoulder: shoulder,
                                            expanded: false, atMinimumWidth: true),
                       B.soloEqualizerInset(earWidth: earWidth, barsWidth: barsWidth,
                                            cardPadding: cardPadding, shoulder: shoulder,
                                            expanded: false, atMinimumWidth: false),
                       "音浪: 同一组几何,顶不顶在下限给出不同答案(判据是「卡片是否最小宽」这个定义性宽度)")

        // ---- hover 展开态贴外缘(「展开要在最边上」) ----
        //
        // 展开态耳朵宽出一大截(默认稳态 252 / 展开 482,单耳 26.5 → 141.5),居中就是
        // 飘在中间。稳态顶在下限的用户 hover 展开时 atMinimumWidth 仍为 true,展开这条
        // guard 排在最前,保证那种情形也贴外缘。
        let expandedEarWidth = (482 - 179 - 20) / 2.0        // 展开默认宽 482,实测刘海 179
        expectEqual(expandedEarWidth, 141.5, "音浪(展开): 展开态单耳 141.5pt")
        expectEqual(B.soloEqualizerInset(earWidth: expandedEarWidth, barsWidth: barsWidth,
                                         cardPadding: cardPadding, shoulder: shoulder,
                                         expanded: true, atMinimumWidth: false), 0,
                    "音浪(展开): 展开一律贴外缘")
        expectEqual(B.soloEqualizerInset(earWidth: expandedEarWidth, barsWidth: barsWidth,
                                         cardPadding: cardPadding, shoulder: shoulder,
                                         expanded: true, atMinimumWidth: true), 0,
                    "音浪(展开): 稳态顶在下限时 hover 展开,展开仍然贴外缘(guard 先看展开)")

        // 源码契约:上面抄的两个常量、以及"只在音浪独占时才推"这条边界。
        let ui = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        let viewSrc = notchCardSource { (try? String(contentsOf: ui.appendingPathComponent($0), encoding: .utf8)) ?? "" }
        let barsSrc = (try? String(contentsOf: ui.appendingPathComponent("EqualizerBars.swift"),
                                   encoding: .utf8)) ?? ""
        expectEqual(viewSrc.isEmpty, false, "音浪居中(契约): 读到 NotchLyricsView.swift")
        expectEqual(barsSrc.isEmpty, false, "音浪居中(契约): 读到 EqualizerBars.swift")
        expectEqual(viewSrc.contains("static let cardHorizontalPadding: CGFloat = 10"), true,
                    "音浪居中(契约): cardHorizontalPadding 仍是 10(上面抄的那份还成立)")
        expectEqual(barsSrc.contains("static let barCount = 5")
                    && barsSrc.contains("static let barWidth: CGFloat = 2.0")
                    && barsSrc.contains("static let spacing: CGFloat = 1.5"), true,
                    "音浪居中(契约): 音浪宽的三个因子仍是 5 / 2.0 / 1.5(合计 16),且条宽与间距都落在整物理像素上")
        expectEqual(viewSrc.contains("NotchWidthBounds.soloEqualizerInset("), true,
                    "音浪居中(契约): 顶行确实走 Core 里那个公式,没在视图里另写一份")
        expectEqual(viewSrc.contains("soloEqualizerLeft ? soloInset(.left, earWidth: leftEarWidth) : 0")
                    && viewSrc.contains("soloEqualizerRight ? soloInset(.right, earWidth: rightEarWidth) : 0"), true,
                    "音浪居中(契约): 两只耳朵都接上了,且只在音浪独占时才推")
        expectEqual(viewSrc.contains("&& leftModule == .none")
                    && viewSrc.contains("equalizerOnRight && rightModule == .none"), true,
                    "音浪居中(契约): 边界是「这只耳朵没有模块」——有模块时仍跟模块一起贴外缘")
        expectEqual(viewSrc.contains("shoulder: controller.island.floats ? 0 : NotchOutline.shoulderRadius(notchHeight: controller.contentTopInset),"), true,
                    "音浪居中(契约): 顶行把卡片肩膀传进公式(漏传 = 最小宽时音浪偏外 2pt)")
        expectEqual(viewSrc.contains("atMinimumWidth: controller.isEarAtMinimumWidth(side)"), true,
                    "音浪居中(契约): 「顶在下限」判据确实从 chrome 传进来了 —— 漏传等于最小宽那档也贴外缘")
        expectEqual(viewSrc.contains("expanded: controller.isExpanded"), true,
                    "音浪居中(契约): 展开态那一档确实接上了 —— 漏传等于展开时又飘回中间")
    }

    // ---- 时间类模块的秒表节拍:相位对齐曲目位置的整秒,不对齐墙钟 ----
    do {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let epoch = Date(timeIntervalSince1970: 0)
        // baseAgeMs: 0 = 锚点刚收到;外推只看 fetchedAt 之后走过的相对时间,测试不受本机时钟影响。
        func anchor(_ progressMs: Int, rate: Double = 1) -> ProgressAnchor {
            ProgressAnchor(durationMs: 600_000, progressMs: progressMs, rate: rate, progressTs: nil,
                           baseAgeMs: 0, fetchedAt: t0)
        }
        func secondAt(_ a: ProgressAnchor, _ date: Date) -> Int { a.extrapolatedPositionMs(now: date) / 1000 }

        let a = anchor(1234)
        let tick = NotchClockPhase.tick(for: a, epoch: epoch)
        expectEqual(abs(tick.start.timeIntervalSince(t0) - 0.766) < 1e-6, true, "秒表节拍: 第一次跳秒 = 位置走到下一个整秒(1.234s → 2s,差 0.766s)")
        expectEqual(tick.interval, 1, "秒表节拍: 1 倍速每秒跳一次")
        expectEqual(secondAt(a, tick.start.addingTimeInterval(-0.002)), 1, "秒表节拍: 跳秒前一刻位置还在 1s")
        expectEqual(secondAt(a, tick.start.addingTimeInterval(0.002)), 2, "秒表节拍: 跳秒后一刻位置正好到 2s")
        expectEqual(secondAt(a, tick.start.addingTimeInterval(tick.interval + 0.002)), 3, "秒表节拍: 下一拍正好到 3s")

        let fast = anchor(1234, rate: 2)
        let fastTick = NotchClockPhase.tick(for: fast, epoch: epoch)
        expectEqual(abs(fastTick.interval - 0.5) < 1e-12, true, "秒表节拍: 2 倍速半秒跳一次")
        expectEqual(secondAt(fast, fastTick.start.addingTimeInterval(-0.002)), 1, "秒表节拍: 2 倍速跳秒前一刻还在 1s")
        expectEqual(secondAt(fast, fastTick.start.addingTimeInterval(0.002)), 2, "秒表节拍: 2 倍速跳秒后一刻到 2s")

        // 倒计时:显示 (总长 − 位置) / 1000 向下取整,跳在位置 ≡ 总长 (mod 1000) 上。
        func remainingAt(_ a: ProgressAnchor, _ total: Int, _ date: Date) -> Int { (total - a.extrapolatedPositionMs(now: date)) / 1000 }
        let down = NotchClockPhase.tick(for: a, epoch: epoch, countdownFromMs: 215_500)
        expectEqual(abs(down.start.timeIntervalSince(t0) - 0.266) < 1e-6, true, "倒计时节拍: 总长 215.5s、位置 1.234s → 第一次跳在位置 1.5s(差 0.266s)")
        expectEqual(remainingAt(a, 215_500, down.start.addingTimeInterval(-0.002)), 214, "倒计时节拍: 跳秒前一刻还剩 214s")
        expectEqual(remainingAt(a, 215_500, down.start.addingTimeInterval(0.002)), 213, "倒计时节拍: 跳秒后一刻还剩 213s")
        expectEqual(remainingAt(a, 215_500, down.start.addingTimeInterval(1.002)), 212, "倒计时节拍: 下一拍还剩 212s")
        expectEqual(NotchClockPhase.tick(for: a, epoch: epoch, countdownFromMs: 215_000), tick, "倒计时节拍: 总长是整秒时跟正计时同相")
        expectEqual(NotchClockPhase.msSinceBoundary(positionMs: 300, countdownFromMs: 215_500), 800, "倒计时节拍: 位置还没到总长的零头时往回绕一秒")
        expectEqual(NotchClockPhase.msSinceBoundary(positionMs: 1234, countdownFromMs: nil), 234, "正计时: 走过整秒的毫秒数")

        let onBoundary = NotchClockPhase.tick(for: anchor(3000), epoch: epoch)
        expectEqual(abs(onBoundary.start.timeIntervalSince(t0) - 1) < 1e-6, true, "秒表节拍: 正好在整秒上时下一拍排在 1s 之后")
        expectEqual(NotchClockPhase.tick(for: anchor(1234, rate: 0), epoch: epoch), NotchClockPhase.Tick(start: epoch, interval: 1),
                    "秒表节拍: 暂停(速率 0)钉在兜底起点上按 1 秒走")

        expectEqual(NotchClockPhase.mmss(ms: 0), "0:00", "时间格式: 0")
        expectEqual(NotchClockPhase.mmss(ms: 999), "0:00", "时间格式: 不足一秒向下取整")
        expectEqual(NotchClockPhase.mmss(ms: 61_999), "1:01", "时间格式: 秒两位补零")
        expectEqual(NotchClockPhase.mmss(ms: -5), "0:00", "时间格式: 负数按 0")
        expectEqual(NotchClockPhase.mmss(ms: 3_600_000), "60:00", "时间格式: 超过一小时仍按分钟累计")
    }

    // ---- 主行显示哪一句:副行开着看当前句,关着看提前亮出的那句(灵动岛与菜单栏共用) ----
    do {
        let current = SyncedLyricLine(romanization: nil, translation: nil, mainText: "当前句", words: nil, wordGroups: nil, side: nil)
        let lead = SyncedLyricLine(romanization: nil, translation: nil, mainText: "提前亮出的下一句", words: nil, wordGroups: nil, side: nil)
        expectEqual(LyricSecondaryLine.off.displayedLine(compactLine: lead, currentLine: current), lead,
                    "主行取句: 副行关着 = 单行展示面提前亮出的那句")
        for kind in [LyricSecondaryLine.nextLine, .translation, .romanization] {
            expectEqual(kind.displayedLine(compactLine: lead, currentLine: current), current,
                        "主行取句: 副行开着(\(kind))= 当前句,不抢跑")
        }
        expectEqual(LyricSecondaryLine.nextLine.displayedLine(compactLine: lead, currentLine: nil), nil,
                    "主行取句: 副行开着、前奏里还没有当前句 = nil(显示间奏占位),不退回提前量那句")
        expectEqual(LyricSecondaryLine.off.displayedLine(compactLine: nil, currentLine: current), nil,
                    "主行取句: 副行关着、长间奏中段没有提前量 = nil,不退回当前句")

        // 展开区「下一句」预览接主行显示的那一句往后数:副行关着时主行提前亮出下一句,预览得是下下句。
        expectEqual(LyricSecondaryLine.off.expandedNextLine(next: "下一句", afterCompact: "下下句"), "下下句",
                    "下一句预览: 副行关着 = 接提前亮出的那句往后数")
        for kind in [LyricSecondaryLine.nextLine, .translation, .romanization] {
            expectEqual(kind.expandedNextLine(next: "下一句", afterCompact: "下下句"), "下一句",
                        "下一句预览: 副行开着(\(kind))= 主行是当前句,接它往后数")
        }
        do {
            // 第 1 句 12000 唱完、第 2 句 12100 开唱;第 2 句 14100 唱完、第 3 句 30000 才开唱。
            let yrc = "[10000,2000](10000,2000,0)first line\n"
                + "[12100,2000](12100,2000,0)second line\n"
                + "[30000,2000](30000,2000,0)third line\n"
            let engine = LyricsSyncEngine()
            engine.load(lyrics: "", lyricsTr: "", lyricsRoma: "", lyricsYRC: yrc, lineBreaks: .all)
            let revealed = engine.surfaceTick(.notch, atMs: 12_050)
            expectEqual([revealed.compactLine?.plainText, revealed.nextText, revealed.compactNextText],
                        ["second line", "second line", "third line"],
                        "下一句预览: 提前量窗口里主行已是第 2 句,按它数是第 3 句(按正在唱的数会跟主行同一句)")
            let singing = engine.surfaceTick(.notch, atMs: 12_500)
            expectEqual([singing.nextText, singing.compactNextText], ["third line", "third line"],
                        "下一句预览: 开唱后两份一样")
            let gap = engine.surfaceTick(.notch, atMs: 20_000)
            expectEqual([gap.compactPlaceholder ? "占位" : "", gap.compactNextText], ["占位", "third line"],
                        "下一句预览: 长间奏里主行是占位,预览是接下来那句")
            let intro = engine.surfaceTick(.notch, atMs: 5_000)
            expectEqual([intro.nextText, intro.compactNextText], ["first line", "first line"],
                        "下一句预览: 还没到第一句时是第一句")
            let last = engine.surfaceTick(.notch, atMs: 30_500)
            expectEqual(last.compactNextText, nil, "下一句预览: 最后一句没有下一句")
        }
        do {
            let view = notchCardSource {
                (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                    .deletingLastPathComponent().appendingPathComponent("lyrimuse/UI/" + $0), encoding: .utf8)) ?? ""
            }
            expectEqual(view.contains("secondary.expandedPreviewText(next: lyrics.nextText, afterCompact: lyrics.compactNextText)")
                        && view.contains("secondary.expandedNextLine(next: lyrics.nextSide, afterCompact: lyrics.compactNextSide)"), true,
                        "下一句预览接线: 文字和声部都按主行显示的那句取(文字在副行这首就是下一句时留空)")
        }

        // 够格的间奏里当前句当作没有:副行开着时主行画「•••」,副行的下一句照旧,译文跟着没有。
        let sung = SyncedLyricLine(romanization: nil, translation: "译文", mainText: "唱完的那句", words: nil, wordGroups: nil, side: nil)
        let masked = LyricSecondaryLine.currentLine(sung, inMarkedInterlude: true)
        expectEqual(masked, nil, "够格间奏: 当前句当作没有")
        expectEqual(LyricSecondaryLine.currentLine(sung, inMarkedInterlude: false), sung, "句间短空档: 当前句照旧")
        expectEqual(LyricSecondaryLine.nextLine.displayedLine(compactLine: nil, currentLine: masked), nil,
                    "够格间奏 + 副行下一句: 主行画「•••」")
        expectEqual(LyricSecondaryLine.nextLine.secondaryText(currentLine: masked, nextLineText: "下一句"), "下一句",
                    "够格间奏 + 副行下一句: 副行照旧显示下一句")
        expectEqual(LyricSecondaryLine.translation.secondaryText(currentLine: masked, nextLineText: "下一句"), nil,
                    "够格间奏 + 副行译文: 不挂唱完那句的译文")

        // 「•••」的窗口:只有单行面的占位才提前 reveal 走完。
        let raw = LyricsGapWindow(startMs: 15_200, endMs: 40_000)
        expectEqual(LyricSecondaryLine.off.gapDotsWindow(raw, compactPlaceholder: true),
                    LyricsGapWindow(startMs: 15_200, endMs: 40_000 - CompactLyricLead.revealMs),
                    "三点窗口: 单行面占位,下一句提前亮出那一刻走完")
        expectEqual(LyricSecondaryLine.off.gapDotsWindow(raw, compactPlaceholder: false), raw,
                    "三点窗口: 单行面前奏,画到第一句开始")
        for kind in [LyricSecondaryLine.nextLine, .translation, .romanization] {
            expectEqual(kind.gapDotsWindow(raw, compactPlaceholder: true), raw,
                        "三点窗口: 副行开着(\(kind)),画到下一句开始")
        }
    }

    // ---- 跳过广告门槛的短缓存 ----
    do {
        let t0 = Date(timeIntervalSince1970: 2_000_000)
        var cache = YouTubeMusicAdSkipper.GateCache()
        expectEqual(cache.lookup(host: "com.google.Chrome", now: t0), nil, "门槛缓存: 空缓存查不到")
        cache.store(.ready, host: "com.google.Chrome", now: t0)
        expectEqual(cache.lookup(host: "com.google.Chrome", now: t0.addingTimeInterval(YouTubeMusicAdSkipper.GateCache.ttl - 0.01)), .ready,
                    "门槛缓存: TTL 以内同一浏览器复用")
        expectEqual(cache.lookup(host: "com.google.Chrome", now: t0.addingTimeInterval(YouTubeMusicAdSkipper.GateCache.ttl)), nil,
                    "门槛缓存: 到 TTL 就失效")
        expectEqual(cache.lookup(host: "com.apple.Safari", now: t0), nil, "门槛缓存: 换了浏览器不复用")
        cache.invalidate()
        expectEqual(cache.lookup(host: "com.google.Chrome", now: t0), nil,
                    "门槛缓存: 插播换到下一条时清掉,上一条的「能跳」不延续")
        expectEqual(YouTubeMusicAdSkipper.GateCache.ttl < YouTubeMusicAdProbe.adRefreshInterval, true,
                    "门槛缓存: TTL 必须短于 5 秒心跳,否则心跳会读到上一拍的旧判定")
        expectEqual(YouTubeMusicAdSkipper.GateCache.ttl < YouTubeMusicAdSkipper.fastStartDelay * 2, true,
                    "门槛缓存: TTL 盖不住两拍快探,开头快探不会全被缓存吃掉")
    }

    // ---- 源码契约:停表 / 窗口可见性 / 跳过广告门槛 / 快捷操作 ----
    do {
        let ui = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        func read(_ name: String) -> String {
            (try? String(contentsOf: ui.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        let view = notchCardSource(read)
        let root = read("NotchWindowRoot.swift")
        let controller = read("NotchLyricsWindowController.swift")
        for (name, text) in [("NotchLyricsView", view), ("NotchWindowRoot", root),
                             ("NotchLyricsWindowController", controller)] {
            expectEqual(text.isEmpty, false, "灵动岛契约: 读到 \(name).swift")
        }

        // 悬停边沿跟控制器对账:窗口收走时控制器清了悬停、视图却还记着「在卡片上」,下一次移上去必须重新算作进入。
        expectEqual(root.contains("let stale = inside && hoveringCard && !controller.isCardHovered"), true,
                    "悬停契约: 视图的边沿记忆跟控制器对账")
        expectEqual(root.contains("let changed = inside != hoveringCard || stale"), true,
                    "悬停契约: 对不上时这一次算边沿")

        // 光标:App 在后台,不开后台光标时卡片上的光标归下层前台 App。跟悬停同一份输入、不等进入延迟;
        // 离开、窗口收走、副本拆掉都要放手,定时器自己也核指针还在不在卡片 / 浮框上。
        let cursorBody: String = {
            guard let a = controller.range(of: "private func syncCardCursor()"),
                  let b = controller.range(of: "private func applyHoverIntent(", range: a.upperBound..<controller.endIndex)
            else { return "" }
            return String(controller[a.lowerBound..<b.lowerBound])
        }()
        expectEqual(sourceHas(cursorBody, "let wants = (cardHovered || editorialHovered || quickAddHovered || soundPanelHovered) && !touch.isActive\n&& (window?.isVisible ?? false)")
                        && cursorBody.contains("BackgroundCursor.setEnabled(true, for: ObjectIdentifier(self))")
                        && cursorBody.contains("NSCursor.arrow.set()"), true,
                    "光标契约: 指针在卡片、简介浮框、「+」列表或声音面板上时打开后台光标、设成箭头")
        expectEqual(cursorBody.contains("cardCursorTimer?.invalidate()")
                        && cursorBody.contains("BackgroundCursor.setEnabled(false, for: ObjectIdentifier(self))"), true,
                    "光标契约: 放手时停定时器、放掉后台光标")
        expectEqual(cursorBody.contains("if hit?.region == .card || onPanel {")
                        && cursorBody.contains("releaseCardCursor()\n        if cardHovered {"), true,
                    "光标契约: 定时器发现指针已不在卡片接指针的部分 / 浮框上就放手,悬停一起放掉")
        expectEqual(sourceHas(controller, "cardHovered = expanded\n        syncCardCursor()\n        applyHoverIntent()")
                        && sourceHas(controller, "editorialHovered = hovered\n        syncCardCursor()\n        applyHoverIntent()"), true,
                    "光标契约: 进出卡片 / 浮框当场同步光标,不等进入延迟")
        expectEqual(sourceHas(controller, "editorialHovered = false\n        syncCardCursor()")
                        && sourceHas(controller, "window?.orderOut(nil)\n        releaseCardCursor()"), true,
                    "光标契约: 窗口收走、副本拆掉时放手")
        let backgroundCursor = read("BackgroundCursor.swift")
        expectEqual(backgroundCursor.contains("private static var holders: Set<ObjectIdentifier> = []")
                        && backgroundCursor.contains("guard isOn != wasOn,"), true,
                    "光标契约: 后台光标按持有方记,最后一个放手才关")

        // 层内停表:NotchLyricsView 自己属性上的 @Environment 读到的是根上的值,拿不到 body 里
        // NotchCardLayerActive 设的层值(同构复现:属性上读 63 次/2 秒不停,子视图里读 0 次)。
        // 只看 NotchLyricsView 结构体本身:NotchScrubber 这类独立子视图在自己的属性上读是对的。
        let viewStruct: String = {
            guard let a = view.range(of: "struct NotchLyricsView: View {"),
                  let b = view.range(of: "\nstruct NotchTransientHost", range: a.upperBound..<view.endIndex)
            else { return "" }
            return String(view[a.lowerBound..<b.lowerBound])
        }()
        expectEqual(viewStruct.isEmpty, false, "停表契约: 切得出 NotchLyricsView 结构体那一段")
        // 换句开销:泛型视图每次求 body 都在运行时按泛型参数现解各个 `some View` 的具体类型,换句时占灵动岛主线程开销的大半
        // (05 章决策 156)。承载方存成存在类型,订阅走它转发的 chromeChanges。
        let chromeSource = read("NotchChromeSource.swift")
        expectEqual([view.contains("struct NotchLyricsView<"),
                     sourceHas(viewStruct, "let controller: any NotchChromeSource"),
                     sourceHas(viewStruct, "@ObservedObject private var chromeChanges: NotchChromeChanges"),
                     sourceHas(viewStruct, "chromeChanges = controller.chromeChanges"),
                     sourceHas(chromeSource, "var chromeChanges: NotchChromeChanges { get }"),
                     sourceHas(chromeSource, "subscription = source.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }"),
                     sourceHas(read("NotchPreviewChrome.swift"), "private(set) lazy var chromeChanges = NotchChromeChanges(self)"),
                     sourceHas(controller, "private(set) lazy var chromeChanges = NotchChromeChanges(self)")],
                    [false, true, true, true, true, true, true, true],
                    "换句开销: NotchLyricsView 不是泛型,承载方的变更经 chromeChanges 原样转发")
        // 关掉的、自动收起的显示面换句时不重求 body:窄订阅代理换句才变的那几项按窗口摆没摆出来停发,摆出来之前同一拍补发
        // 最新一份(05 章决策 157)。
        do {
            let source = CurrentValueSubject<String?, Never>("a")
            let gate = SurfaceFeedGate()
            let sink = FeedSink()
            let subscription = source.gated(by: gate.$isLive, assign: \FeedSink.line, on: sink)
            source.send("b")
            let live = (sink.line, sink.writes)
            gate.set(false)
            source.send("c")
            source.send("d")
            let held = (sink.line, sink.writes)
            gate.set(true)
            let resumed = (sink.line, sink.writes)
            gate.set(false)
            gate.set(true)
            source.send("d")
            let unchanged = (sink.line, sink.writes)
            withExtendedLifetime(subscription) {}
            expectEqual([live.0, held.0, resumed.0, unchanged.0], ["b", "b", "d", "d"],
                        "换句停发: 摆着时照发,收起时停在收起前那一句,摆出来那一刻补发最新的")
            expectEqual([live.1, held.1, resumed.1, unchanged.1], [2, 2, 3, 3],
                        "换句停发: 收起期间一次都不写,摆出来只补一次,跟已发过的一样不再写")
        }
        // 锁屏时悬浮歌词、平时那份灵动岛停发换句、整窗透明;掀开时先补当前句,不透明排在后一圈(05 章决策 232)。
        do {
            let source = CurrentValueSubject<String?, Never>("a")
            let gate = SurfaceFeedGate()
            let sink = FeedSink()
            let feed = source.gated(by: gate.$isLive, assign: \FeedSink.line, on: sink)
            let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 80, height: 60), styleMask: [.borderless],
                                  backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            let veil = ScreenLockVeil()
            var latest = "a"
            var lifts = 0
            veil.willLift = { lifts += 1; source.send(latest) }
            let cover = veil.cover(gate) { window }
            /// 主队列里此刻排着的都跑完为止:自己这一块排在它们后面,它跑到了前面的就都跑过了。
            func drainMainQueue() {
                var drained = false
                DispatchQueue.main.async { drained = true }
                let deadline = Date().addingTimeInterval(10)
                while !drained, Date() < deadline { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
            }

            veil.setLocked(true)
            source.send("b")
            source.send("c")
            expectEqual([sink.line, "\(sink.writes)", "\(window.alphaValue)"], ["a", "1", "0.0"], "锁屏盖住: 锁着时一句都不写,整窗透明")
            latest = "d"
            veil.lift()
            expectEqual([sink.line, "\(sink.writes)", "\(window.alphaValue)"], ["d", "2", "0.0"],
                        "锁屏盖住: 掀开先算到当前句、只补这一次,这时窗口还透明着")
            drainMainQueue()
            expectEqual(window.alphaValue, 1, "锁屏盖住: 补完下一圈才恢复不透明")
            veil.setLocked(true)
            source.send("e")
            expectEqual([sink.line ?? "", "\(window.alphaValue)"], ["e", "1.0"], "锁屏盖住: 提前掀开后再报一遍锁着,不会又盖上")
            veil.setLocked(false)
            expectEqual([lifts, sink.writes], [1, 3], "锁屏盖住: 解锁通知到时已经掀开,不再补一遍")

            // 锁着时窗口收起又摆出来(暂停时隐藏、又开始放):照样停着;解锁那刻收着的,摆出来才补。
            veil.setLocked(true)
            gate.set(false)
            source.send("f")
            gate.set(true)
            source.send("g")
            expectEqual([sink.line ?? "", "\(gate.isLive)", "\(window.alphaValue)"], ["e", "false", "0.0"],
                        "锁屏盖住: 锁着时窗口收起又摆出来,照样停发、照样透明")
            gate.set(false)
            latest = "h"
            veil.setLocked(false)
            drainMainQueue()
            expectEqual([sink.line ?? "", "\(gate.isLive)", "\(window.alphaValue)"], ["e", "false", "1.0"],
                        "锁屏盖住: 解锁时窗口收着,不发、但不再透明")
            gate.set(true)
            expectEqual(sink.line, "h", "锁屏盖住: 解锁后窗口摆出来那一刻补最新的一句")

            veil.setLocked(true)
            let lateGate = SurfaceFeedGate()
            let lateWindow = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
            lateWindow.isReleasedWhenClosed = false
            let lateCover = veil.cover(lateGate) { lateWindow }
            expectEqual([lateGate.isLive ? 1 : 0, lateWindow.alphaValue], [0, 0], "锁屏盖住: 锁着时才建出来的窗口一接上就盖住")
            veil.lift()
            veil.setLocked(false)
            veil.setLocked(true)
            drainMainQueue()
            expectEqual(window.alphaValue, 0, "锁屏盖住: 掀开后马上又锁上,排着的恢复不作数")
            veil.setDebug(locked: false)
            veil.setDebug(locked: nil)
            expectEqual(veil.isVeiled, true, "锁屏盖住: 调试交还按真实的锁屏状态")
            withExtendedLifetime((feed, cover, lateCover)) {}
        }
        let lockDelegate = read("../AppDelegate.swift")
        let lifting = sourceBody("private func startLiftingLockVeil()", in: lockDelegate)
        let liftIfUnlocked = sourceBody("private func liftLockVeilIfUnlocked(activated app: NSRunningApplication? = nil)", in: lockDelegate)
        // 前台 App 的 bundle id 要同步等系统服务回话:没盖着时一次都不读,盖着时只在后台读。
        expectEqual([sourceCount(lifting, "bundleIdentifier"), sourceCount(liftIfUnlocked, "bundleIdentifier")], [0, 1],
                    "锁屏盖住(接线): 换前台 App 的回调里不读它的 bundle id,只有盖着时那一处读")
        expectEqual(sourceHas(liftIfUnlocked, "{\nguard ScreenLockVeil.shared.isVeiled else { return }\nTask {\nlet locked = await Task.detached(priority: .userInitiated) {\napp?.bundleIdentifier == \"com.apple.loginwindow\" || MainThreadThrottle.screenIsLocked()\n}.value\nif !locked { ScreenLockVeil.shared.lift() }"), true,
                    "锁屏盖住(接线): 没盖着直接返回;盖着时在后台先认锁屏界面、再问锁没锁,都不是才掀")
        let overlayWindowSource = read("LyricsOverlayWindowController.swift")
        let changeStage = read("OverlayLineChangeStage.swift")
        expectEqual([sourceHas(lockDelegate, "ScreenLockVeil.shared.setLocked(screenIsLocked)"),
                     sourceHas(lockDelegate, "startLiftingLockVeil()\n startObservingScreenLock()"),
                     sourceHas(lifting, "veil.willLift = { LocalPlaybackSource.shared.catchUpLines() }"),
                     sourceHas(lifting, "forName: Notification.Name(\"com.apple.shieldWindowLowered\")"),
                     sourceHas(lifting, "MainActor.assumeIsolated { self?.liftLockVeilIfUnlocked(activated: app) }"),
                     sourceHas(liftIfUnlocked, "guard ScreenLockVeil.shared.isVeiled else { return }"),
                     sourceHas(sourceBody("private func startObservingScreenLock()", in: lockDelegate),
                               "(NSWorkspace.sessionDidBecomeActiveNotification, { $0.sessionIsInactive = false $0.rereadDisplayAfterWake() $0.liftLockVeilIfUnlocked() })"),
                     sourceHas(overlayWindowSource, "screenLockVeil = ScreenLockVeil.shared.cover(surfaceFeed) { [weak self] in self?.window }"),
                     sourceHas(overlayWindowSource, "if !ScreenLockVeil.shared.isVeiled { window?.alphaValue = 1 }"),
                     sourceHas(controller, "if !presentsOnLockScreen {\n ScreenLockVeil.shared.cover(surfaceFeed) { [weak self] in self?.window }.store(in: &subscriptions)"),
                     sourceHas(controller, "replacement.alphaValue = oldPanel.alphaValue"),
                     sourceHas(changeStage, "let animates = (window?.alphaValue ?? 1) > 0"),
                     sourceHas(changeStage, "if let old = main, !animates {"),
                     sourceHas(changeStage, "pendingLateIn = !firstUpdate && animates")],
                    Array(repeating: true, count: 14),
                    "锁屏盖住(接线): 锁屏界面收走就掀、解锁通知、换前台、切回这个用户兜底;两种窗口都接、锁屏上那份不接;透明着换句不走动画")
        let notchFeed = read("NotchPlayback.swift")
        expectEqual([sourceHas(notchFeed, "init(gate: SurfaceFeedGate? = nil, settings: AnyPublisher<AppSettings, Never>? = nil) {\n if let gate { gateSub = gate.$isLive.sink { [live] in live.send($0) } }"),
                     notchFeed.contains("gated(by: live, assign: \\.currentLine, on: self)"),
                     notchFeed.contains("gated(by: live, assign: \\.displayLine, on: self)"),
                     notchFeed.contains("gated(by: live, assign: \\.secondaryText, on: self)"),
                     notchFeed.contains("gated(by: live, assign: \\.nextLineText, on: self)"),
                     notchFeed.contains("gated(by: live, assign: \\.currentLineFillSettled, on: self)"),
                     notchFeed.contains("self?.displayLine = $0") || notchFeed.contains("self?.currentLine = $0"),
                     sourceHas(viewStruct, "_playback = StateObject(wrappedValue: NotchPlayback(gate: controller.feedGate, settings: controller.lookSettingsChanges))"),
                     sourceHas(controller, "var feedGate: SurfaceFeedGate? { surfaceFeed }"),
                     sourceHas(controller, "surfaceFeed.set(true)\n window?.orderFrontRegardless()"),
                     sourceHas(controller, "defer {\n syncFeedGate()"),
                     sourceHas(controller, "self.window?.orderOut(nil) // isVanished 保持 true:下次露面从刘海里长出来\n self.syncFeedGate()")],
                    [true, true, true, true, true, true, false, true, true, true, true, true],
                    "换句停发: 灵动岛换句才变的几项走闸,窗口上屏之前开闸、收走之后关闸")
        // 展开的多行列表有自己的数据源,漏了这道闸时关掉的灵动岛每换一句照样重算整张列表。行和序号必须一起停:只停一边,补发之前
        // 拿的是旧序号对新歌的行。
        let listFeed = sourceBody("private final class NotchLyricListFeed: ObservableObject", in: read("NotchExpandedLyricList.swift"))
        expectEqual(["gapMarkers", "currentLineIndex", "scrollLineIndex", "overlapping", "currentGapIndex", "fillSettled", "clockRunning",
                     "timingEpoch", "lines"].filter { !listFeed.contains("gated(by: live, assign: \\.\($0), on: self)") }, [],
                    "换句停发: 展开的多行列表,行、序号、时钟都走闸")
        expectEqual([sourceHas(listFeed, "if let gate { gateSub = gate.$isLive.sink { [live] in live.send($0) } }"),
                     sourceHas(viewStruct, "bannerTint: accentOrWhite, gate: controller.feedGate, settings: controller.lookSettingsChanges)")],
                    [true, true], "换句停发: 展开的多行列表接的是灵动岛窗口那道闸")
        expectEqual(viewStruct.contains("private var cardLayerActive"), false,
                    "停表契约: NotchLyricsView 不许在自己的属性上按层读 notchCardLayerActive(那样藏着的那份永不停表)")
        expectEqual(view.components(separatedBy: "NotchLayerActiveReader {").count - 1 >= 2, true,
                    "停表契约: 主歌词行与广告倒计时都经 NotchLayerActiveReader 在层内读")
        expectEqual(view.contains("layerKaraokeLine(words: words, layerActive: layerActive, restingAlignment: restingAlignment, followAnchorX: followAnchorX)")
                    && view.contains("lyricContent(layerActive: layerActive)"), true,
                    "停表契约: 逐字歌词行与其余占位吃的是层内读到的值")
        expectEqual(view.contains("currentLineFillSettled || !layerActive,"), true,
                    "停表契约: 逐字歌词行按层内的值停表")
        expectEqual(view.contains("isVisible: layerActive"), true, "停表契约: 间奏三点按层内的值停表")
        expectEqual(view.contains(".transformEnvironment(\\.notchCardLayerActive) { $0 = $0 && active }"), true,
                    "停表契约: 层修饰器与外层取与,不覆盖(外层是窗口可见性)")
        expectEqual(view.contains(".environment(\\.notchCardLayerActive, active)"), false,
                    "停表契约: 层修饰器不许直接覆盖成本层的值(会把窗口不可见时的停表冲掉)")

        // 迷你进度条:时钟走 FrameTimeline,只包住已播段和两个时间数字,偏移按钮那组不在时钟里(05 章决策 62)。
        expectEqual(view.contains("TimelineView(.animation("), false,
                    "进度条契约: 灵动岛不用 TimelineView(.animation) —— 进程里有 SwiftUI ScrollView 时每拍要渲染两次")
        expectEqual(view.components(separatedBy: "FrameTimeline(minimumInterval: Self.tickInterval, paused: !ticking)").count - 1, 3,
                    "进度条契约: 已播段和两个时间数字各一个时钟")
        expectEqual([sourceHas(read("NotchScrubber.swift"), "static let tickInterval: Double = 0.1"),
                     FrameCadence.linkRate(intervals: [0.1], displayRate: 60) == 10, FrameCadence.linkRate(intervals: [0.1], displayRate: 120) == 10],
                    [true, true, true], "进度条契约: 一秒重画 10 次,display link 跟着降到 10Hz")
        expectEqual(sourceHas(view, "if showsLyricsOffsetControls {\n                    lyricsOffsetControls"), true,
                    "进度条契约: 偏移按钮直接排在时间行里,不在时钟闭包里")
        expectEqual(root.contains(".environment(\\.frameClock, frameClock)"), true, "进度条契约: 时钟挂在这扇灵动岛窗口上")

        // 窗口看不见时整卡停表:SwiftUI 不会因遮挡 / orderOut 自己停 TimelineView(.animation)。
        expectEqual(root.contains(".environment(\\.notchCardLayerActive, controller.isSurfaceVisible)"), true,
                    "可见性契约: 根上把窗口可见性注入成层值的根")
        expectEqual(controller.contains("NSWindow.didChangeOcclusionStateNotification, object: panel"), true,
                    "可见性契约: 每扇灵动岛窗口(含镜像副本)都监听自己的遮挡变化")
        expectEqual(controller.contains("@Published private(set) var isSurfaceVisible = true"), true,
                    "可见性契约: 初值按可见算(上屏前 occlusionState 也是不可见,不能先停表)")
        expectEqual(controller.components(separatedBy: "removeObserver(occlusionObserver)").count - 1, 4,
                    "可见性契约: deinit、换窗口、重挂遮挡通知前与 teardown 都摘掉旧的那条")
        let notchWindow = read("NotchLyricsWindow.swift")
        expectEqual(sourceHas(notchWindow, "hidesOnDeactivate = false")
                    && sourceHas(notchWindow, ".canJoinAllSpaces, .fullScreenAuxiliary")
                    && sourceHas(notchWindow, "level = .screenSaver"), true,
                    "切到其他应用或全屏桌面时保留置顶非激活面板")
        expectEqual(sourceHas(controller, """
            if !presentsOnLockScreen {
                activeSpaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
                    forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
            """) && controller.contains("self?.scheduleSpaceRecovery()"), true,
                    "桌面恢复契约: 主实例与镜像副本都盯切桌面;锁屏那份不挂,不换掉挪进锁屏那层的窗口(05 章决策 188)")
        expectEqual(sourceHas(controller, "NotchVisibility.spaceRecoveryDelay(hidesInFullScreen: AppSettings.shared.notchHideInFullScreen)"), true,
                    "桌面恢复契约: 隔多久查按「全屏时隐藏」走 Core 那一份")
        let recoverBody = sourceBody("private func recoverAfterSpaceChange(force: Bool = false)", in: controller)
        let beforeReplace = recoverBody.components(separatedBy: "replacePanel(from: panel)").first ?? ""
        expectEqual(!recoverBody.isEmpty && recoverBody.contains("replacePanel(from: panel)")
                    && sourceHas(recoverBody, "let isOnActiveSpace = !force && panel.isOnActiveSpace")
                    && sourceHas(recoverBody, "guard windowIsVisible, NotchVisibility.needsSpaceReassert("), true,
                    "桌面恢复契约: 窗口在屏上、Core 判要恢复才换窗口;force 只当作不在当前桌面")
        expectEqual(beforeReplace.contains("spaceLog.debug("), true,
                    "桌面恢复契约: 每次切桌面的例行检查只写 debug")
        expectEqual(beforeReplace.contains(".notice(") || beforeReplace.contains(".error(")
                    || beforeReplace.contains(".info(") || beforeReplace.contains(".fault("), false,
                    "桌面恢复契约: 不需要恢复时不写 notice / error,正常系统上切桌面不留日志")
        let teardownBody = sourceBody("func teardown()", in: controller)
        expectEqual(sourceHas(teardownBody, "if let activeSpaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(activeSpaceObserver) self.activeSpaceObserver = nil }")
                    && sourceHas(teardownBody, "spaceRecoveryWork?.cancel()")
                    && sourceHas(teardownBody, "spaceRecoveryVerificationWork?.cancel()")
                    && sourceHas(teardownBody, "NotificationCenter.default.removeObserver(occlusionObserver)"), true,
                    "桌面恢复契约: teardown 跟遮挡通知一样摘掉切桌面通知、撤掉排着的检查和核对")
        let deinitBody = sourceBody("deinit {", in: controller)
        expectEqual(deinitBody.contains("removeObserver(activeSpaceObserver)") && deinitBody.contains("spaceRecoveryWork?.cancel()")
                    && deinitBody.contains("spaceRecoveryVerificationWork?.cancel()"), true,
                    "桌面恢复契约: deinit 同样摘掉、撤掉")
        expectEqual(sourceHas(controller, "\"windowNumber\": window?.windowNumber ?? 0, \"onActiveSpace\": window?.isOnActiveSpace ?? false")
                    && sourceHas(controller, "\"spaceReplacements\": spaceReplacementCount"), true,
                    "桌面恢复契约: debug/state 的 notch 报当前窗口号、在不在当前桌面、换过几次")
        expectEqual(sourceHas(controller, "static func debugRecoverSpace(force: Bool) {")
                    && sourceHas(controller, "shared.recoverAfterSpaceChange(force: force)"), true,
                    "桌面恢复契约: debug/space-recover 走同一条恢复路径")
        let spaceGuard = read("SpaceMembershipGuard.swift"), overlayForSpace = read("LyricsOverlayWindowController.swift")
        let miniPanel = read("LyricsMiniPanel.swift")
        let guardCheck = sourceBody("private func check(force: Bool)", in: spaceGuard)
        expectEqual(sourceHas(guardCheck, "guard let window, window.isVisible, force || !window.isOnActiveSpace else { return }")
                    && sourceHas(guardCheck, "let behavior = window.collectionBehavior window.collectionBehavior = [] window.collectionBehavior = behavior window.orderFrontRegardless()"), true,
                    "桌面恢复契约: 悬浮歌词、迷你窗只在窗口在屏上、不在当前桌面时重设自己那套 collectionBehavior 再摆到前面")
        expectEqual(sourceHas(spaceGuard, "NotchVisibility.spaceRecoveryDelay(hidesInFullScreen: hidesInFullScreen())")
                    && spaceGuard.contains("forName: NSWorkspace.activeSpaceDidChangeNotification"), true,
                    "桌面恢复契约: 轻量补救同样按「全屏时隐藏」定隔多久查")
        expectEqual(sourceHas(overlayForSpace, "spaceGuard = SpaceMembershipGuard(window: window, name: \"overlay\", hidesInFullScreen: { AppSettings.shared.overlayHideInFullScreen })"), true,
                    "桌面恢复契约: 悬浮歌词挂轻量补救,按它自己的全屏时隐藏")
        expectEqual(sourceHas(miniPanel, "spaceGuard = SpaceMembershipGuard(window: panel, name: \"mini\", hidesInFullScreen: { AppSettings.shared.lyricsWindowMiniHideInFullScreen })")
                    && sourceHas(sourceBody("private static func release()", in: miniPanel), "spaceGuard?.stop() spaceGuard = nil"), true,
                    "桌面恢复契约: 迷你窗建面板时挂、放掉面板时停")
        let replacementBody: String = {
            guard let a = controller.range(of: "private func replacePanel(from oldPanel: NotchLyricsWindow"),
                  let b = controller.range(of: "private func observeOcclusionState", range: a.upperBound..<controller.endIndex)
            else { return "" }
            return String(controller[a.lowerBound..<b.lowerBound])
        }()
        let oldCloseAt = replacementBody.range(of: "oldPanel.close()")?.lowerBound
        let controllerAssignmentAt = replacementBody.range(of: "window = replacement")?.lowerBound
        expectEqual(replacementBody.contains("let hostContainer = oldPanel.contentView")
                    && replacementBody.contains("replacement.contentView = hostContainer")
                    && oldCloseAt != nil && controllerAssignmentAt != nil && oldCloseAt! < controllerAssignmentAt!
                    && replacementBody.contains("replacement.onScrollWheel = { [weak self] event in self?.handleScrollWheel(event) }")
                    && replacementBody.contains("replacement.setFrame(frame, display: false)")
                    && replacementBody.contains("replacement.orderFrontRegardless()")
                    && replacementBody.contains("passThrough?.replaceWindow(replacement, freshHitTesting: freshHitTesting)")
                    && replacementBody.contains("observeOcclusionState(of: replacement)")
                    && replacementBody.contains("NotchEditorialPanel.shared.close(ifOwner: oldPanel)")
                    && replacementBody.contains("replacement.sharingType = AppSettings.shared.notchHideDuringScreenCapture ? .none : .readWrite")
                    && !replacementBody.contains("isVanished =")
                    && !replacementBody.contains("surfaceFeed.set(false)"), true,
                    "桌面恢复契约: 新窗口接管原托管视图、穿透、遮挡通知和截屏设置,不重建播放 / 歌词树")
        expectEqual(replacementBody.contains("if oldPanel.ignoresMouseEvents, !freshHitTesting { replacement.ignoresMouseEvents = true }")
                    && !replacementBody.contains("replacement.ignoresMouseEvents = oldPanel.ignoresMouseEvents")
                    && !replacementBody.contains("ignoresMouseEvents = false"), true,
                    "桌面恢复契约: 新窗口只照搬 ignoresMouseEvents = true;显式设 false 会连透明处都接点击(05 章决策 126)")
        expectEqual(notchWindow.contains("static let spaceCollectionBehavior: NSWindow.CollectionBehavior = [\n        .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle\n    ]")
                    && notchWindow.contains("collectionBehavior = Self.spaceCollectionBehavior"), true,
                    "桌面恢复契约: 新窗口与重试都用同一套 collectionBehavior")
        expectEqual(controller.contains("let step = NotchVisibility.step(") && controller.contains("let stillShow = NotchVisibility.shouldShow("), true,
                    "显隐契约: 控制器按 Core 的 NotchVisibility 决定显示 / 隐藏,延迟隐藏到点的复核也走同一份")
        expectEqual(controller.contains("(!hideWhenNotPlaying || isPlayingNow || alertHold)")
                    || controller.contains("(!self.hideWhenNotPlaying || PlaybackCoordinator.shared.isPlayingSmoothed"), false,
                    "显隐契约: 控制器里不许再内联写一份「该不该显示」的判据")
        expectEqual(controller.components(separatedBy: "coveredByFullScreen: coveredByFullScreen)").count - 1
                    + controller.components(separatedBy: "coveredByFullScreen: self.coveredByFullScreen)").count - 1, 4,
                    "全屏契约: 立刻判定、延迟隐藏到点的复核、切桌面后的恢复判定和换窗口后的核对都带上全屏条件")
        expectEqual(controller.contains("hiddenForNoLyrics"), false,
                    "无歌词收起契约: 灵动岛没有歌词时只收歌词行,不进显隐判据")
        expectEqual(sourceHas(controller, "AppSettings.shared.$notchCollapseLyricsWhenNoLyrics\n            .combineLatest(PlaybackCoordinator.shared.$currentTrackLacksLyrics)"), true,
                    "无歌词收起契约: 每个实例(含镜像副本)自己订阅开关与「这首有没有歌词」,值从 sink 参数拿")
        expectEqual(sourceHas(controller, "let shows = NotchVisibility.showsLyrics(\nsetting: lyricsPlacement.presentation(currentLineInEar: currentLineInEar) == .belowRow,\ncollapsedForNoLyrics: lyricsCollapsedForNoLyrics)")
                    && controller.components(separatedBy: "applyShowsLyrics()").count - 1 == 4, true,
                    "无歌词收起契约: 卡片读的 showsLyrics 由 Core 合成,「显示歌词」三档、无歌词、几何重算三路变化都重算")
        expectEqual(controller.contains("subscriptions.removeAll()"), true, "无歌词收起契约: 副本 teardown 摘掉订阅")
        expectEqual(sourceHas(controller, "NotchCardLayout.isCollapsed(collapsesWhenPaused: collapsesWhenPaused, isPlaying: isPlayingNow,")
                    && sourceHas(controller, "collapsesDuringAds: collapsesDuringAds, isAdBreak: isAdBreakNow, isExpanded: isExpanded)")
                    && sourceHas(controller, "AppSettings.shared.$notchCollapsesDuringAds.removeDuplicates().sink"), true,
                    "广告时收起契约: 暂停、广告各看各的开关,每个实例自己订阅「广告时收起」")
        let notchAppSettings = read("../Settings/AppSettings.swift")
        expectEqual(sourceHas(notchAppSettings, "static let defaultNotchHideInFullScreen = false")
                    && sourceHas(notchAppSettings, "notchHideInFullScreen = (defaults.object(forKey: Keys.notchHideInFullScreen) as? Bool)\n?? Self.defaultNotchHideInFullScreen"), true,
                    "全屏时默认保留灵动岛，已有的手动隐藏偏好优先")
        expectEqual(sourceHas(notchAppSettings, "static let defaultNotchGlassStyle = LyricsGlassStyle.default")
                    && sourceHas(notchAppSettings, "notchGlassStyle = defaults.string(forKey: Keys.notchGlassStyle)\n.flatMap(LyricsGlassStyle.init(rawValue:)) ?? Self.defaultNotchGlassStyle")
                    && sourceHas(read("NotchSettingsRows.swift"), "LyricsGlassPicker(selection: $settings.notchGlassStyle, tuning: $settings.notchGlassTuning)")
                    && sourceHas(read("NotchSettingsRows.swift"), "settings.notchGlassStyle = AppSettings.defaultNotchGlassStyle"), true,
                    "灵动岛玻璃单独重置，初始值与整个风格重置共用玻璃默认样式")
        expectEqual(sourceHas(notchAppSettings, "notchCollapsesDuringAds = collapsesWhenPaused\n            defaults.set(collapsesWhenPaused, forKey: Keys.notchCollapsesDuringAds)")
                    && notchStageSource(read).contains("settings.notchCollapsesDuringAds = AppSettings.defaultNotchCollapsesDuringAds"), true,
                    "广告时收起契约: 没存过时继承「暂停时收起」(原来那颗连广告一起收)并写回;「恢复默认」覆盖它")
        let overlayController = read("LyricsOverlayWindowController.swift")
        expectEqual(sourceHas(overlayController, "AppSettings.shared.$hideWhenNoLyrics\n            .combineLatest(PlaybackCoordinator.shared.$currentTrackLacksLyrics)")
                    && overlayController.contains("let shouldShow = OverlayVisibility.shouldShow(isVisible: isVisible, hiddenForNoLyrics: hiddenForNoLyrics,"), true,
                    "无歌词隐藏契约: 悬浮歌词订阅自己那一份开关,并进显隐判据")
        expectEqual(sourceHas(controller, "AppSettings.shared.$notchHideInFullScreen\n            .combineLatest(FullScreenSpaceMonitor.shared.$fullScreenDisplays)"), true,
                    "全屏契约: 每个实例(含镜像副本)自己订阅开关与全屏表,值从 sink 参数拿")
        expectEqual(sourceHas(controller, "let screen = resolvedScreen()\n        let covered = FullScreenSpaces.covers("), true,
                    "全屏契约: 按这扇窗自己所在的屏判,不看别的屏")
        expectEqual(controller.contains("let hide = !presentsOnLockScreen && NotchVisibility.fullScreenHides(enabled: enabled, coveredByFullScreenApp: covered)"), true,
                    "全屏契约: 启用全屏隐藏后按 Core 判定整卡显隐，锁屏单独处理")
        expectEqual(controller.contains("safeAreaInsets.top ?? 0) > 0") || controller.contains("lyricsOffByFullScreen"), false,
                    "全屏契约: 不再按有没有刘海区别对待(刘海屏也整卡隐藏,不是只收歌词行)")
        expectEqual(controller.contains("subscriptions.removeAll()"), true, "全屏契约: teardown 摘掉订阅")
        expectEqual(view.contains("isPlaying: playback.isPlayingNow && surfaceVisible"), true,
                    "可见性契约: 顶行音浪看不见时按暂停处理")
        expectEqual(view.contains("if let anchor = playback.anchor, surfaceVisible {"), true,
                    "可见性契约: 顶行时间模块看不见时不排表")

        // 跳过广告:没确认能跳不给键;nil 之后不收摊;换条重判;bundle id 每拍现读。
        let center = read("YouTubeMusicAdSkipCenter.swift")
        expectEqual(center.contains("guard let state, state != .notInAd else { return }"), false,
                    "跳过门槛契约: 脚本没跑成(nil)不许收摊(偶发超时会让整条广告再也探不到)")
        expectEqual(center.contains("if state == .notInAd { return }"), true, "跳过门槛契约: 只有广告结束才收摊")
        expectEqual(center.contains("let bundleID = await MainActor.run { LocalPlaybackSource.shared.lastResolvedBundleID }"), true,
                    "跳过门槛契约: 浏览器 bundle id 每一拍现读")
        expectEqual(center.contains("p.$title.removeDuplicates().sink"), true,
                    "跳过门槛契约: 插播里换到下一条广告(只有标题在变)时重新判")
        expectEqual(center.contains("guard gatedAdTitle != title else { return }"), true,
                    "跳过门槛契约: 同一条广告不重起轮询(开始那一拍两条订阅前后脚到)")
        expectEqual(center.contains("if nextAdInBreak { YouTubeMusicAdSkipper.invalidateGateCache() }"), true,
                    "跳过门槛契约: 换条时清掉上一条的缓存判定")
        expectEqual(sourceHas(center, "autoAttempts = 0\n        autoStopped = false"), true,
                    "自动跳过契约: 换到下一条广告时按键次数清零")

        // 快捷操作:收听统计那颗(枚举值 lastfm)连着任一个账号时出现,落点是统计来源那一边的详情页(12 章决策 128)。
        expectEqual(sourceHas(view, "case .lastfm: return ListeningStatsHub.shared.source != nil"), true,
                    "快捷操作契约: 收听统计键连着 Last.fm 或 ListenBrainz 时画")
        expectEqual(view.contains("AppActions.shared.requestSettings(.account(ListeningStatsHub.shared.source?.accountDestination ?? .lastfm))"), true,
                    "快捷操作契约: 收听统计键翻到统计来源那一边的详情页")

        // 快捷操作:喜欢那颗只在播放器有「喜欢」、不在广告里时画,排最左(出现 / 消失时别的键不挪),展开时回读状态。
        expectEqual(sourceHas(view, "case .favorite: return favorited != nil && !controller.isAdBreakNow"), true,
                    "快捷操作契约: 喜欢键只在 isFavorited 非 nil、不在广告里时画")
        expectEqual(sourceHas(view, "quickActionButton(favorited ? \"heart.fill\" : \"heart\", key: \"favorite\","), true,
                    "快捷操作契约: 喜欢键的气泡认固定的 key")
        expectEqual(NotchQuickSlots.default.rows[0].first ?? nil, .close, "快捷操作契约: 默认格子最右是关闭")
        expectEqual(sourceHas(view, "ForEach(slots.visibleCells(row, visibleSlots: visibleSlots, available: available), id: \\.slot) { visible in")
                    && !view.contains("id: \\.offset) { _, cell in"), true,
                    "快捷操作契约: 灵动岛按格子画,看得见几格按宽度算;每格的身份是格号,不是从左数第几格(05 章决策 186)")
        expectEqual(sourceHas(view, "Color.clear.frame(width: CGFloat(NotchQuickAction.cellWidth),"), true,
                    "快捷操作契约: 空格子照样占一格的宽")
        let chrome = read("NotchChromeSource.swift")
        expectEqual(sourceHas(chrome, "contentWidth: Double(expandedCardWidth - 2 * NotchMetrics.expandedContentInset),"), true,
                    "快捷操作契约: 一行看得见几格按展开卡的真实宽度算")
        expectEqual(sourceHas(chrome, "showsArtwork: expandedTrackInfoShowsArtwork,"), true,
                    "快捷操作契约: 格子数按设置算,不随广告态变(广告期间文字不画也不多出格子)")
        expectEqual(sourceHas(view, "let visibleSlots = controller.expandedQuickVisibleSlots")
                    && sourceHas(view, "ForEach(0..<slots.usedRowCount(visibleSlots: visibleSlots), id: \\.self) { row in"), true,
                    "快捷操作契约: 画格子和留头部高度读同一个可见格数")
        expectEqual(sourceHas(controller, "!= self.quickSlots.usedRowCount(visibleSlots: self.expandedQuickVisibleSlots)\n                self.quickSlots = slots\n                if rowsChanged { self.recomputeGeometry(animate: false) }"), true,
                    "快捷操作契约: 控制器镜像格子,用的行数变了重算几何(两行头部更高)")
        expectEqual(sourceHas(controller, "transaction.disablesAnimations = true\n            withTransaction(transaction) {\n                let rowsChanged = slots.usedRowCount(visibleSlots: self.expandedQuickVisibleSlots)"), true,
                    "快捷操作契约: 格子变化在关掉动画的事务里应用(带着动画改灵动岛窗口尺寸会布局循环崩溃)")
        expectEqual(read("NotchQuickActionsEditor.swift").contains("withAnimation("), false,
                    "快捷操作契约: 编辑区改格子不包 withAnimation")
        expectEqual(sourceHas(read("NotchChromeSource.swift"), "expandedQuickActionRows: NotchQuickEdit.shownRowCount(quickSlots, visibleSlots: expandedQuickVisibleSlots, editing: quickEditing)"), true,
                    "快捷操作契约: 卡片布局按用了几行留头部高度")
        let expandedSettings = sourceBody("struct NotchExpandedSettingsRows: View {", in: read("../SettingsView.swift"))
        expectEqual(sourceHas(expandedSettings, "SettingsRowGroupStack {\nNotchQuickActionsEditor()")
                    && sourceHas(expandedSettings, "NotchBehaviorToggleTile(item: .expandedShowsQuickActions)")
                    && sourceHas(expandedSettings, "isOn: $settings.notchInlineHeader")
                    && sourceHas(expandedSettings, "isOn: actionVisible(.toggleLyrics)")
                    && sourceHas(expandedSettings, "isOn: actionVisible(.close)"), true,
                    "展开时的编辑区在最上面，总开关、合并顶行和两颗快捷按钮各有开关")
        expectEqual(sourceHas(read("NotchSettingsRows.swift"), "settings.notchQuickSlots = .default"), true,
                    "快捷操作契约: 「展开时」恢复默认连格子一起恢复")
        expectEqual(sourceHas(view, "case .shuffle, .repeatMode: return playback.fullPlaybackMode != nil"), true,
                    "快捷操作契约: 随机、循环只在播放器此刻两样都能切时画")
        expectEqual(sourceHas(view, "case .lockOverlay: return controller.classicOverlayOn"), true,
                    "快捷操作契约: 锁定位置只在悬浮歌词开着时画")
        expectEqual(sourceHas(view, "quickActionButton(action.symbolName, label: L10n.t(\"上一首\"), command: .previous, withheldReason: playback.controlsWithheldReason) {\ntransport { MusicPlaybackController.previousTrack() }"), true,
                    "快捷操作契约: 快捷操作里的播放键先查自动化权限")
        expectEqual(sourceHas(view, "label: L10n.t(\"播放/暂停\"),\nwithheldReason: playback.controlsWithheldReason) {\ntransport { PlaybackCoordinator.shared.userTogglePlayPause() }")
                    && sourceHas(view, "quickActionButton(action.symbolName, label: L10n.t(\"下一首\"), command: .next, withheldReason: playback.controlsWithheldReason) {")
                    && view.components(separatedBy: "withheldReason: playback.controlsWithheldReason").count - 1 == 3, true,
                    "快捷操作契约: 只有上一首 / 播放暂停 / 下一首三颗跟播放控制被拦下(05 章决策 186)")
        let quickButton = sourceBody("private func quickActionButton(", in: view)
        expectEqual(sourceHas(quickButton, "let hint = withheldReason ?? label")
                    && sourceHas(quickButton, "let opacity = withheldReason != nil ? PlaybackCoordinator.withheldControlOpacity : (lit ? 1 : (dimmed ? 0.4 : 0.75))")
                    && quickButton.components(separatedBy: "QuickActionHint(key: hintKey, text: hint)").count - 1 == 2
                    && sourceHas(quickButton, ".onChange(of: hint) { _, newHint in")
                    && !quickButton.contains("text: label)"), true,
                    "快捷操作契约: 播放控制被拦下时压到 withheldControlOpacity,悬停和 debug/notch-hint 说原因,跟下面那排一样")
        expectEqual(sourceHas(controller, "AppSettings.shared.$showLyricsInMenuBar.removeDuplicates().sink { [weak self] on in\n            self?.menuBarLyricsOn = on")
                    && sourceHas(controller, "AppSettings.shared.$lockPosition.removeDuplicates().sink { [weak self] on in\n            self?.overlayLocked = on"), true,
                    "快捷操作契约: 菜单栏歌词、锁定位置的点亮状态跟着设置变")
        expectEqual(sourceHas(view, "case .seekBackward, .seekForward: return PlaybackCoordinator.shared.acceptsSeek"), true,
                    "快捷操作契约: 快退快进只在播放器能拖进度时画")
        expectEqual(sourceHas(view, "case .volumeDown, .volumeUp, .mute: return controller.soundVolume != nil"), true,
                    "快捷操作契约: 音量三颗只在播放器报得出音量时画")
        expectEqual(sourceHas(view, "case .copyLine: return !(playback.currentLine?.plainText ?? \"\").isEmpty"), true,
                    "快捷操作契约: 拷贝当前歌词只在这句有文字时画")
        expectEqual(sourceHas(view, "case .lastfmLove: return controller.loveAvailable"), true,
                    "快捷操作契约: 喜欢只在统计来源那一边写得了、在放歌时画")
        expectEqual(sourceHas(view, "AppSettings.shared.notchSecondaryLine = NotchQuickAction.nextSecondaryLine(after: AppSettings.shared.notchSecondaryLine)"), true,
                    "快捷操作契约: 切换副行按点下去那一刻的档位往后轮")
        expectEqual([sourceHas(controller, "$isVisible\n .combineLatest($expandedShowsQuickActions, $quickSlots)\n .map { visible, shows, slots in visible && shows && slots.placed.contains(.lastfmLove) }\n .removeDuplicates()\n .sink { [weak self] wants in self?.setLoveDemand(wants) }"),
                     sourceHas(controller, "private func setLoveDemand(_ wants: Bool) {\n guard wants != retainsLove else { return }"),
                     controller.contains("slots.placed.contains(.lastfmLove)\n        guard"),
                     sourceBody("AppSettings.shared.$notchQuickSlots.removeDuplicates().sink", in: controller).contains("Lastfm")],
                    [true, true, false, false],
                    "快捷操作契约: 这扇灵动岛开着、展开画快捷操作、格子里放了 Last.fm 喜欢才去读状态,retain / release 成对;关掉、锁屏那份藏起来就放手(05 章决策 185)")
        expectEqual(sourceHas(controller, "setEditorialDemand(false)\n        if retainsLove {\n            retainsLove = false\n            ListeningLoveCoordinator.shared.release()"), true,
                    "快捷操作契约: 副本 / 锁屏实例拆掉时放掉自己那份喜欢")
        do {
            expectEqual(Q.seekTarget(from: 30_000, forward: true, durationMs: 200_000), 40_000, "快进: 往后 10 秒")
            expectEqual(Q.seekTarget(from: 5_000, forward: false, durationMs: 200_000), 0, "快退: 不早于开头")
            expectEqual(Q.seekTarget(from: 195_000, forward: true, durationMs: 200_000), 200_000, "快进: 不晚于结尾")
            expectEqual(Q.seekTarget(from: 30_000, forward: true, durationMs: nil), 40_000, "快进: 不知道时长只夹开头")
            expectEqual(LyricSecondaryLine.allCases.map { Q.nextSecondaryLine(after: $0) },
                        Array(LyricSecondaryLine.allCases.dropFirst()) + [LyricSecondaryLine.allCases[0]],
                        "切换副行: 按顺序往后轮,最后一档回到第一档")
        }
        do {
            expectEqual(Set(Q.paletteOrder), Set(Q.allCases), "可添加: 每一种都在候选栏里")
            expectEqual(Q.paletteOrder.count, Q.allCases.count, "可添加: 候选栏里不重复")
            let order = Q.PaletteGroup.allCases
            let groups = Q.paletteOrder.map { order.firstIndex(of: $0.paletteGroup) ?? -1 }
            expectEqual(groups, groups.sorted(), "可添加: 候选栏按组排,同一组挨在一起")
            // 「打开菜单栏面板」:可选、默认不放,存取认 rawValue,拼错的读回来是空格(05 章决策 166)。
            expectEqual(Q(rawValue: "menubar-panel"), .menuBarPanel, "打开菜单栏面板: rawValue 是 menubar-panel")
            expectEqual(Q.menuBarPanel.paletteGroup, .surfaces, "打开菜单栏面板: 在「窗口与显示」组")
            expectEqual(Q.paletteOrder.firstIndex(of: .menuBarPanel).map { Q.paletteOrder[$0 - 1] }, .menuBarLyrics,
                        "打开菜单栏面板: 候选栏里紧跟「菜单栏歌词」")
            expectEqual(NotchQuickSlots.default.placed.contains(.menuBarPanel), false, "打开菜单栏面板: 默认格子里没有")
            let stored = NotchQuickSlots.default.placing(.menuBarPanel, row: 1, slot: 0).stored
            expectEqual(stored[1].first, "menubar-panel", "打开菜单栏面板: 存成 rawValue")
            expectEqual(NotchQuickSlots.fromStored(stored, legacy: nil).rows[1].first ?? nil, .menuBarPanel,
                        "打开菜单栏面板: 存了再读回来还在原格")
            expectEqual(NotchQuickSlots.fromStored([["close", "menubar-panels"]], legacy: nil).rows[0].prefix(2).map { $0 },
                        [.close, nil], "打开菜单栏面板: 认不出的值读回来是空格,别的格不动")
            expectEqual(NotchQuickSlots.default.addingToFirstEmpty(.menuBarPanel, visibleSlots: 8).rows[0][6], .menuBarPanel,
                        "打开菜单栏面板: 点一下放进第一个空格")
        }
        // 「打开菜单栏面板」的画法与动作:跟空闲面板那颗同图标、同文案、同动作;任何时候都画得出。
        do {
            let editor = read("NotchQuickActionsEditor.swift")
            expectEqual(sourceHas(editor, "case .menuBarPanel: return LyrimuseAction.toggleMenuBarPanelHotkey.iconName")
                        && sourceHas(editor, "case .menuBarPanel: return L10n.t(\"打开菜单栏面板\")"), true,
                        "打开菜单栏面板(契约): 编辑区图标取快捷键那一枚,名字复用已有文案")
            expectEqual(sourceHas(editor, "let addable = NotchQuickAction.paletteOrder.filter { $0.isDivider || !placed.contains($0) }"), true,
                        "打开菜单栏面板(契约): 「可添加」按 paletteOrder 列,新键自然在里面")
            let settingsView = read("../SettingsView.swift")
            expectEqual(sourceHas(settingsView, "SettingsPopoverShell(title: L10n.t(\"展开时\"), width: 640) {\nNotchExpandedSettingsRows()")
                        && sourceHas(settingsView, "SettingsGroupCard(title: L10n.t(\"展开时\")) { NotchExpandedSettingsRows() }"), true,
                        "打开菜单栏面板(契约): 「展开时」浮层和「全部设置」抽屉装的是同一份编辑区")
            expectEqual(sourceHas(view, "case .menuBarPanel:\n"
                                  + "// 同空闲面板那颗:面板开在这颗键正下方,开着时再点是收起(05 章决策 167)。\n"
                                  + "quickActionButton(action.symbolName, label: L10n.t(\"打开菜单栏面板\")) {\n"
                                  + "controller.toggleMenuBarPanel(from: quickMenuBarPanelProbe.view)\n}\n"
                                  + ".background(NotchViewProbeView(probe: quickMenuBarPanelProbe))"), true,
                        "打开菜单栏面板(契约): 展开卡上那颗按这颗键的位置开面板")
            let availableBody = sourceBody("private func quickActionAvailable(_ action: NotchQuickAction, favorited: Bool?) -> Bool {", in: view)
            expectEqual(availableBody.isEmpty, false, "打开菜单栏面板(契约): 读到 available")
            expectEqual(availableBody.contains(".menuBarPanel"), false, "打开菜单栏面板(契约): 不设显示条件,放进格子就画")
        }
        do {
            let n = NotchQuickSlots.slotsPerRow
            func row(_ items: [Q?]) -> [Q?] { items + Array(repeating: nil, count: n - items.count) }
            // 读设置
            expectEqual(NotchQuickSlots.fromStored(nil, legacy: nil), .default, "格子: 都没存过用默认")
            expectEqual(NotchQuickSlots.fromStored([["close", "", "settings"], ["favorite"]], legacy: nil).rows,
                        [row([.close, nil, .settings]), row([.favorite])], "格子: 空格是 \"\",中间能留空")
            expectEqual(NotchQuickSlots.fromStored([["close", "bogus", "close"], []], legacy: nil).rows[0], row([.close]),
                        "格子: 认不出的当空格,同一颗键只留先出现的")
            expectEqual(NotchQuickSlots.fromStored([[]], legacy: nil).rows.map(\.count), [n, n], "格子: 补齐到两行、每行固定格数")
            expectEqual(NotchQuickSlots.fromStored([Array(repeating: "divider", count: n + 4)], legacy: nil).rows[0].count, n, "格子: 超出的格子截掉")
            expectEqual(NotchQuickSlots.fromStored(nil, legacy: ["favorite", "search-lyrics", "divider", "settings", "close"]).rows[0],
                        row([.close, .settings, .divider, .searchLyrics, .favorite]), "格子: 旧的一串排法靠右摆、顺序不变")
            expectEqual(NotchQuickSlots.fromStored(nil, legacy: ["favorite", "row-break", "settings", "close"]).rows,
                        [row([.favorite]), row([.close, .settings])], "格子: 旧排法的换行变成第二行")
            expectEqual(NotchQuickSlots.fromStored(NotchQuickSlots.default.stored, legacy: nil), .default, "格子: 存了再读回来一样")
            expectEqual(NotchQuickSlots.fromStored([], legacy: ["close"]).rows[0], row([]), "格子: 有格子就不看旧排法")
            // 行数与已放的键
            expectEqual(NotchQuickSlots.default.usedRowCount(visibleSlots: 12), 1, "格子: 第二行空着是一行")
            expectEqual(NotchQuickSlots(rows: [[], [nil, nil, .close]]).usedRowCount(visibleSlots: 12), 2, "格子: 第二行看得见的格子里有东西就是两行")
            expectEqual(NotchQuickSlots(rows: [[], [nil, nil, .close]]).usedRowCount(visibleSlots: 2), 1,
                        "格子: 第二行的键全在看不见的格子里(卡片调窄后)不空留一行(05 章决策 143)")
            expectEqual(NotchQuickSlots.default.placed, [.close, .settings, .lastfm, .toggleLyrics, .favorite], "默认隐藏搜索歌词，已放的键不算分隔线")
            expectEqual(NotchQuickSlots(rows: [[nil, .close, nil, .settings]]).lastFilled(row: 0), 3, "格子: 最左一格有东西的位置")
            // 放、挪、清
            let base = NotchQuickSlots(rows: [[.close, nil, .settings]])
            expectEqual(base.placing(.favorite, row: 0, slot: 1).rows[0], row([.close, .favorite, .settings]), "格子: 放进空格")
            expectEqual(base.placing(.close, row: 1, slot: 4).rows, [row([nil, nil, .settings]), row([nil, nil, nil, nil, .close])],
                        "格子: 放已经在别处的键是挪过来,原处空出")
            expectEqual(base.placing(.divider, row: 0, slot: 5).placing(.divider, row: 0, slot: 6).rows[0],
                        row([.close, nil, .settings, nil, nil, .divider, .divider]), "格子: 分隔线可以放好几条")
            expectEqual(base.moving(fromRow: 0, fromSlot: 0, toRow: 0, toSlot: 2).rows[0], row([.settings, nil, .close]),
                        "格子: 拖到有东西的格子是对调")
            expectEqual(base.moving(fromRow: 0, fromSlot: 2, toRow: 1, toSlot: 0).rows, [row([.close]), row([.settings])],
                        "格子: 拖到第二行的空格")
            expectEqual(base.clearing(row: 0, slot: 0).rows[0], row([nil, nil, .settings]), "格子: 清空一格,别的不挪")
            expectEqual(base.placing(.favorite, row: 5, slot: 0), base, "格子: 越界不动")
            expectEqual(base.addingToFirstEmpty(.favorite, visibleSlots: 6).rows[0], row([.close, .favorite, .settings]),
                        "格子: 点一下放进第一行从右数第一个空格")
            let fullFirst = NotchQuickSlots(rows: [[.close, .settings]])
            expectEqual(fullFirst.addingToFirstEmpty(.favorite, visibleSlots: 2).rows, [row([.close, .settings]), row([.favorite])],
                        "格子: 第一行看得见的格子满了放第二行")
            expectEqual(NotchQuickSlots(rows: [[.close], [.settings]]).addingToFirstEmpty(.favorite, visibleSlots: 1),
                        NotchQuickSlots(rows: [[.close], [.settings]]), "格子: 看得见的格子都满了不放")
            // 灵动岛上画什么(从左往右)
            let all: (Q) -> Bool = { _ in true }
            let gappy = NotchQuickSlots(rows: [[.close, nil, .settings, .divider, .favorite]])
            expectEqual(gappy.visibleRow(0, visibleSlots: 10, available: all), [.favorite, .divider, .settings, nil, .close],
                        "画法: 从左往右,中间空格保留,左边起头的空格不画")
            expectEqual(gappy.visibleRow(0, visibleSlots: 3, available: all), [.settings, nil, .close],
                        "画法: 窄了少的是最左边那几格,右边位置不挪")
            expectEqual(gappy.visibleRow(0, visibleSlots: 10, available: { $0 != .favorite }), [.settings, nil, .close],
                        "画法: 画不出的键不占位置,它旁边落单的分隔线一起收掉")
            expectEqual(NotchQuickSlots(rows: [[.close, .favorite, .settings]]).visibleRow(0, visibleSlots: 10, available: { $0 != .favorite }),
                        [.settings, .close], "画法: 中间画不出的键不占位置,旁边的键补上")
            expectEqual(gappy.visibleRow(1, visibleSlots: 10, available: all), [], "画法: 空行什么都不画")
            expectEqual(gappy.visibleRow(0, visibleSlots: 0, available: all), [], "画法: 一格都放不下就不画")
            // 宽度
            expectEqual(Q.capacity(contentWidth: 436, showsArtwork: true, showsText: true, artworkSide: 32), 436 - 40 - 128,
                        "宽度: 内容区减封面、文字最小宽和间距")
            expectEqual(Q.capacity(contentWidth: 436, showsArtwork: false, showsText: false, artworkSide: 32), 436 - 8,
                        "宽度: 四项文字全关时空的文字列还在,它跟按钮区之间那份间距照样扣(05 章决策 186)")
            expectEqual(Q.capacity(contentWidth: 436, showsArtwork: true, showsText: false, artworkSide: 32), 436 - 40 - 8,
                        "宽度: 只开封面时扣封面、两份间距")
            // 头部 HStack(spacing: 8) 里恒有文字列(四项全关时是空的、宽 0),按钮区画出来的宽 + 前面各块 + 间距不超出内容区。
            var overflows: [String] = []
            for width in stride(from: 120.0, through: 640, by: 1) {
                for artwork in [false, true] {
                    for text in [false, true] {
                        let cap = Q.capacity(contentWidth: width, showsArtwork: artwork, showsText: text, artworkSide: 32)
                        let n = min(Q.slotsThatFit(capacity: cap), NotchQuickSlots.slotsPerRow)
                        guard n > 0 else { continue }
                        let row = Double(n) * Q.cellWidth + Double(n - 1) * Q.cellSpacing
                        let used = (artwork ? 32 + Q.headerSpacing : 0) + (text ? Q.minTextWidth : 0) + Q.headerSpacing
                        if used + row > width + 0.001 { overflows.append("w\(Int(width)) a\(artwork) t\(text)") }
                    }
                }
            }
            expectEqual(overflows.prefix(5).map { $0 }, [], "宽度: 按钮区不超出内容区右边界(封面 / 文字开关四种组合 × 120~640 每 1pt)")
            expectEqual(Q.capacity(contentWidth: 100, showsArtwork: true, showsText: true, artworkSide: 32), 0, "宽度: 不会是负数")
            expectEqual([Q.slotsThatFit(capacity: 22), Q.slotsThatFit(capacity: 45), Q.slotsThatFit(capacity: 46),
                         Q.slotsThatFit(capacity: 0)], [1, 1, 2, 0], "宽度: 一格 22、格间 2")
            expectEqual(NotchExpandedMetrics.trackInfoHeight(showsArtwork: true, showsTitle: true, showsArtist: true, showsAlbum: true,
                                                             showsActions: true, actionRows: 2), 46,
                        "高度: 两行格子 22 + 2 + 22,比三行文字高")
            expectEqual(NotchExpandedMetrics.trackInfoHeight(showsArtwork: true, showsTitle: true, showsArtist: true, showsAlbum: true,
                                                             showsActions: true, actionRows: 1), 39, "高度: 一行时还是文字说了算")
            expectEqual(NotchExpandedMetrics.trackInfoHeight(showsArtwork: false, showsTitle: false, showsArtist: false, showsAlbum: false,
                                                             showsActions: false, actionRows: 2), 0, "高度: 快捷操作关着时行数不算")
        }
        expectEqual(sourceHas(view, "label: favorited ? L10n.t(\"取消喜欢\") : L10n.t(\"喜欢\")) {\n                        PlaybackCoordinator.shared.toggleIslandFavorite()"), true,
                    "快捷操作契约: 喜欢键向播放器核实状态，实心和空心使用同一种颜色")
        let centered = sourceBody("private var centeredPlaybackControls: some View", in: read("NotchLyricsView+TopRow.swift"))
        expectEqual([sourceHas(centered, "state.map { $0 ? \"heart.fill\" : \"heart\" } ?? \"heart.slash\"")
                     && sourceHas(centered, "tint: accentOrWhite, glyphOpacity: state == nil ? 0.7 : 1"),
                     sourceHas(centered, "PlaybackCoordinator.shared.toggleIslandFavorite()"),
                     sourceHas(centered, ".disabled(controller.isAdBreakNow)")], [true, true, true],
                    "常驻爱心: 已赞实心、未赞空心，读不到状态仍可点按补授权，广告期间禁用")
        expectEqual([sourceHas(controller, "Publishers.CombineLatest4($isVisible, $isSurfaceVisible, $hasTrack, $isAdBreakNow)"),
                     sourceHas(controller, "centered || (expanded && actions && slots.placed.contains(.favorite))"),
                     sourceHas(controller, ".switchToLatest()\n.sink { _ in PlaybackCoordinator.shared.refreshVisibleFavorite() }")],
                    [true, true, true], "可见时同步播放器中的点赞变化，收起快捷操作或隐藏窗口后停表")
        expectEqual(sourceHas(view, "(lit ? 1 : (dimmed ? 0.4 : 0.75))")
                    && sourceHas(view, "glyphOpacity: opacity,\n                               restingLevel: lit ? 0.16 : 0"), true,
                    "快捷操作契约: 点亮样式同随机 / 循环键(字形全亮 + 0.16 淡底)")
        expectEqual(view.contains("p.$isFavorited.removeDuplicates().sink { [weak self] in self?.isFavorited = $0 }"), true,
                    "快捷操作契约: 灵动岛镜像协调器的 isFavorited")
        expectEqual(sourceHas(controller, "if hoverOpening, expandedShowsQuickActions || centeredControls, !isAdBreakNow {\n            PlaybackCoordinator.shared.refreshFavorited()"), true,
                    "快捷操作契约: 展开时回读一次喜欢状态")
        expectEqual(controller.contains("let hoverOpening = opening && expandedByUser && !alertHold && !milestoneHold")
                    && controller.contains("if hoverOpening, expandedShowsControls || placed.contains(.shuffle) || placed.contains(.repeatMode),"), true,
                    "展开回读契约: 只在指针悬停展开时回读播放模式 / 喜欢,提醒、报喜撑开时不读;格子里放了随机 / 循环键也回读模式")
        expectEqual(sourceHas(controller, "if hoverOpening, !isAdBreakNow, !placed.isDisjoint(with: [.volumeUp, .volumeDown, .mute]) {\n            PlaybackCoordinator.shared.refreshVolume()"), true,
                    "展开回读契约: 格子里有调音量 / 静音键时回读音量")
        // 卡片宽度只有协议扩展一份公式,真窗口和控制器算屏幕矩形都读它。
        expectEqual(root.contains("private var cardWidth: CGFloat { controller.cardWidth }")
                    && view.contains("var cardWidth: CGFloat { cardLayout.cardWidth }")
                    && controller.contains("return NSRect(x: window.frame.midX - cardWidth / 2"), true,
                    "卡片宽度契约: 收起态宽度只有 NotchChromeSource.cardWidth 一份,光标判定用的屏幕矩形也读它")
        // 歌词行高度那条订阅按副行的 sink 参数算展开区要不要留「下一句」。
        expectEqual(controller.contains(".removeDuplicates { $0.height == $1.height }")
                    && sourceHas(controller, "userToggle: AppSettings.shared.notchExpandedShowsNextLine, secondary: row.secondary)\n if self.expandedShowsNextLine != nextLine { self.expandedShowsNextLine = nextLine }\n self.recomputeGeometry(animate: false)"), true,
                    "willSet 契约: 改副行时重算窗口高度用新副行判「下一句」那一行,不回退去读 AppSettings 里的旧值")

        // 主行取句的规则只有 Core 一份。
        expectEqual(view.contains("secondary.displayedLine(compactLine: compact, currentLine: current)"), true,
                    "主行取句契约: 灵动岛调 Core 的 displayedLine")
        expectEqual(view.contains("showsSecondaryRow ? current : compact"), false,
                    "主行取句契约: 灵动岛不许再内联写一份取句规则")
        expectEqual(view.contains("Publishers.CombineLatest4(p.$notchLyrics.map(\\.compactLine), shownCurrentLine,"), true,
                    "间奏三点契约: 主行取句吃的是间奏里当作没有的当前句")
        expectEqual(view.contains("Publishers.CombineLatest3(shownCurrentLine, p.$notchLyrics.map(\\.nextText)"), true,
                    "间奏三点契约: 副行文本吃同一份当前句")
        expectEqual(view.contains("raw?.isMarked(in: markers) ?? false"), true,
                    "间奏三点契约: 只有够格的间奏才换成「•••」")
        expectEqual(view.contains("playback.shownSecondaryLine.gapDotsWindow(raw, compactPlaceholder: playback.compactShowsPlaceholder)"), true,
                    "间奏三点契约: 三点窗口走 Core 的 gapDotsWindow")
        expectEqual(view.contains("NotchClockPhase.tick(for: anchor, epoch: clockEpoch, countdownFromMs: countdownFromMs)")
                    && view.contains("for: anchor, countdownFromMs: module == .remaining ? playback.currentDurationMs : nil)")
                    && view.contains("NotchTimeFormat.clockSchedule(for: anchor, countdownFromMs: total)")
                    && view.contains("positionMs: Double(clock.positionMs), countdownFromMs: clock.durationMs)"), true,
                    "秒表契约: 剩余时长、广告还剩按倒计时的边界跳秒")
        expectEqual(view.contains("NotchClockPhase.tick(for: anchor, epoch: clockEpoch"), true,
                    "秒表契约: App 侧的 schedule 由 Core 的 NotchClockPhase 算")
    }

    // ---- 窗口显示 / 隐藏决策 ----
    do {
        // 该不该在屏上
        expectEqual(V.shouldShow(isVisible: false, hideWhenNotPlaying: false, isPlaying: true, alertHold: true, coveredByFullScreen: false), false,
                    "显隐: 灵动岛关着,什么都不显示")
        expectEqual(V.shouldShow(isVisible: true, hideWhenNotPlaying: false, isPlaying: false, alertHold: false, coveredByFullScreen: false), true,
                    "显隐: 没开「暂停时隐藏」时暂停也显示")
        expectEqual(V.shouldShow(isVisible: true, hideWhenNotPlaying: true, isPlaying: false, alertHold: false, coveredByFullScreen: false), false,
                    "显隐: 开了「暂停时隐藏」且没在播 = 藏")
        expectEqual(V.shouldShow(isVisible: true, hideWhenNotPlaying: true, isPlaying: true, alertHold: false, coveredByFullScreen: false), true,
                    "显隐: 开了「暂停时隐藏」但在播 = 显示")
        expectEqual(V.shouldShow(isVisible: true, hideWhenNotPlaying: true, isPlaying: false, alertHold: true, coveredByFullScreen: false), true,
                    "显隐: 「发现新播放器」提醒挂着时即使没在播也要显示")
        expectEqual(V.shouldShow(isVisible: true, hideWhenNotPlaying: false, isPlaying: true, alertHold: false,
                                 coveredByFullScreen: true), false,
                    "显隐: 选择全屏时隐藏，在播也藏")
        expectEqual(V.shouldShow(isVisible: true, hideWhenNotPlaying: true, isPlaying: false, alertHold: true,
                                 coveredByFullScreen: true), false,
                    "显隐: 全屏压过「发现新播放器」提醒")

        // 稳态歌词行:「显示歌词」开着且没被无歌词收起才画
        expectEqual(V.showsLyrics(setting: true, collapsedForNoLyrics: false), true, "歌词行: 开着、有歌词 = 画")
        expectEqual(V.showsLyrics(setting: true, collapsedForNoLyrics: true), false,
                    "歌词行: 「纯音乐/无歌词时收起歌词行」生效 = 只留顶行")
        expectEqual(V.showsLyrics(setting: false, collapsedForNoLyrics: false), false, "歌词行: 「显示歌词」关着 = 不画")
        expectEqual(V.showsLyrics(setting: false, collapsedForNoLyrics: true), false, "歌词行: 两个都收 = 不画")

        expectEqual(N.lacksLyrics(isInstrumental: true, hasNoLyrics: false), true, "无歌词隐藏: 纯音乐算没有歌词")
        expectEqual(N.lacksLyrics(isInstrumental: false, hasNoLyrics: true), true, "无歌词隐藏: 搜完没词算没有歌词")
        expectEqual(N.lacksLyrics(isInstrumental: false, hasNoLyrics: false), false,
                    "无歌词隐藏: 还在搜 / 断网 / 有歌词都不算")
        expectEqual(N.hides(enabled: false, lacksLyrics: true), false, "无歌词隐藏: 开关关着不藏")
        expectEqual(N.hides(enabled: true, lacksLyrics: true), true, "无歌词隐藏: 开关开着、没有歌词才藏")
        expectEqual(N.hides(enabled: true, lacksLyrics: false), false, "无歌词隐藏: 有歌词不藏")


        expectEqual(V.fullScreenHides(enabled: true, coveredByFullScreenApp: true), true,
                    "全屏处理: 启用全屏隐藏时整卡隐藏，刘海屏也一样")
        expectEqual(V.fullScreenHides(enabled: false, coveredByFullScreenApp: true), false, "全屏处理: 开关关着不处理")
        expectEqual(V.fullScreenHides(enabled: true, coveredByFullScreenApp: false), false, "全屏处理: 不在全屏 Space 不处理")

        // 哪块屏的当前 Space 是全屏(CGSCopyManagedDisplaySpaces 的形状)
        func space(_ id: Int, full: Bool) -> [String: Any] {
            full ? ["ManagedSpaceID": id, "TileLayoutManager": ["TileSpaces": []]] : ["ManagedSpaceID": id]
        }
        func display(_ id: String, current: Int, _ spaces: [[String: Any]]) -> [String: Any] {
            ["Display Identifier": id, "Current Space": ["ManagedSpaceID": current], "Spaces": spaces]
        }
        let spaces = [space(1, full: false), space(1124, full: true), space(14, full: false)]
        expectEqual(FullScreenSpaces.fullScreenDisplays(in: [display("abcd-1", current: 1, spaces)]), [],
                    "全屏判定: 当前是普通桌面,别的 Space 里有全屏 App 不算")
        expectEqual(FullScreenSpaces.fullScreenDisplays(in: [display("abcd-1", current: 1124, spaces)]), ["ABCD-1"],
                    "全屏判定: 当前 Space 带 TileLayoutManager = 全屏,标识转大写")
        expectEqual(FullScreenSpaces.fullScreenDisplays(in: [display("A", current: 1124, spaces), display("B", current: 14, spaces)]), ["A"],
                    "全屏判定: 各屏各算,只收当前是全屏的那块")
        expectEqual(FullScreenSpaces.fullScreenDisplays(in: [["Display Identifier": "A"], display("B", current: 99, spaces)]), [],
                    "全屏判定: 字段缺失 / 当前 Space 不在列表里 = 不算全屏")
        expectEqual(FullScreenSpaces.covers(screenID: "a", isMainScreen: false, fullScreenDisplays: ["A"]), true,
                    "全屏判定: 屏幕 UUID 大小写不敏感")
        expectEqual(FullScreenSpaces.covers(screenID: "B", isMainScreen: true, fullScreenDisplays: ["A"]), false,
                    "全屏判定: 别的屏全屏,这块屏照常显示")
        expectEqual(FullScreenSpaces.covers(screenID: "B", isMainScreen: true, fullScreenDisplays: ["MAIN"]), true,
                    "全屏判定: 不分屏幕 Space 时的 Main 对应主屏")
        expectEqual(FullScreenSpaces.covers(screenID: "B", isMainScreen: false, fullScreenDisplays: ["MAIN"]), false,
                    "全屏判定: Main 只对应主屏")
        expectEqual(FullScreenSpaces.covers(screenID: nil, isMainScreen: false, fullScreenDisplays: ["A"]), false,
                    "全屏判定: 取不到屏幕标识 = 不隐藏")

        func step(_ show: Bool, visible: Bool = true, last: Bool?, vanished: Bool = false,
                  reduce: Bool = false, pending: Bool = false) -> V.Step {
            V.step(shouldShow: show, isVisible: visible, lastApplied: last, isVanished: vanished,
                   reduceMotion: reduce, hasPendingHide: pending)
        }
        // 显示
        expectEqual(step(true, last: nil), .show(orderFront: true, replayReveal: true), "显隐: 冷启动上屏 + 播出场动画")
        expectEqual(step(true, last: false), .show(orderFront: true, replayReveal: true), "显隐: 从藏着到显示 = 上屏 + 出场动画")
        expectEqual(step(true, last: true), .show(orderFront: false, replayReveal: false),
                    "显隐: 已经在屏上又进来一次 = 一次 WindowServer 事务都不发、不重播动画")
        expectEqual(step(true, last: true, vanished: true), .show(orderFront: false, replayReveal: true),
                    "显隐: 缩回动画中途又播放了 = 窗口还在屏上,只让卡片从刘海里重新撑开")
        // 隐藏
        expectEqual(step(false, last: false), .alreadyHidden, "显隐: 本来就藏着 = 只作废挂着的延迟隐藏")
        expectEqual(step(false, last: true), .startVanish, "显隐: 暂停时隐藏 = 先缩回刘海再 orderOut")
        expectEqual(step(false, last: true, pending: true), .keepPendingVanish, "显隐: 已经在等缩回动画 = 不重排")
        expectEqual(step(false, visible: false, last: true), .hideNow, "显隐: 用户关掉灵动岛 = 立刻隐藏,不做缩回动画")
        expectEqual(step(false, last: nil), .hideNow, "显隐: 窗口还没显示过 = 立刻隐藏")
        expectEqual(step(false, last: true, reduce: true), .hideNow, "显隐: 减弱动态效果 = 立刻隐藏")
        expectEqual(step(false, visible: false, last: true, pending: true), .hideNow,
                    "显隐: 等缩回动画期间用户关掉灵动岛 = 立刻隐藏,不等那条动画")

        // 切桌面后的恢复判定:灵动岛开着、按显隐判据该显示、窗口不在当前桌面,三条同时成立才恢复(05 章决策 188)。
        func reassert(_ isVisible: Bool, _ shouldShow: Bool, _ isOnActiveSpace: Bool) -> Bool {
            V.needsSpaceReassert(isVisible: isVisible, shouldShow: shouldShow, isOnActiveSpace: isOnActiveSpace)
        }
        expectEqual(reassert(true, true, false), true, "桌面恢复: 该显示却不在当前桌面 = 恢复")
        expectEqual(reassert(false, true, false), false, "桌面恢复: 灵动岛关着 = 不恢复(哪怕 shouldShow 是旧值)")
        expectEqual(reassert(true, false, false), false, "桌面恢复: 按显隐判据该藏 = 不恢复,走常规显示路径")
        expectEqual(reassert(true, true, true), false, "桌面恢复: 已在当前桌面 = 不动")
        let combos: [(Bool, Bool, Bool)] = [
            (true, true, true), (true, true, false), (true, false, true), (true, false, false),
            (false, true, true), (false, true, false), (false, false, true), (false, false, false),
        ]
        expectEqual(combos.map { reassert($0.0, $0.1, $0.2) },
                    [false, true, false, false, false, false, false, false],
                    "桌面恢复: 八个组合里只有「开着 + 该显示 + 不在当前桌面」要恢复")
        // 隔多久查:开着「全屏时隐藏」要晚于全屏判定补读的 0.6 秒,不然切进全屏桌面时先摆出来再被藏掉。
        let fullScreenSettle: Double = {
            let src = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("lyrimuse/UI/FullScreenSpaceMonitor.swift"), encoding: .utf8)) ?? ""
            guard let r = src.range(of: "private static let settleDelay: TimeInterval = ") else { return .nan }
            return Double(src[r.upperBound...].prefix { $0 == "." || $0.isNumber }) ?? .nan
        }()
        expectEqual(fullScreenSettle == 0.6, true, "桌面恢复: 读到全屏判定补读的间隔")
        expectEqual(V.spaceRecoveryDelay(hidesInFullScreen: true) > fullScreenSettle, true,
                    "桌面恢复: 开着全屏时隐藏,等全屏判定补读完再查")
        expectEqual(V.spaceRecoveryDelay(hidesInFullScreen: false), 0.2, "桌面恢复: 关着全屏时隐藏,0.2 秒就查")
    }

    // ---- 源码契约:专辑简介的三个入口 ----
    do {
        let ui = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        func read(_ name: String) -> String {
            (try? String(contentsOf: ui.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        let view = notchCardSource(read), stage = notchStageSource(read)
        let controller = read("NotchLyricsWindowController.swift"), window = read("LyricsWindowView.swift")
        let store = read("EditorialNotes.swift")
        for (name, text) in [("NotchLyricsView", view), ("NotchEditorStage", stage), ("NotchLyricsWindowController", controller),
                             ("LyricsWindowView", window), ("EditorialNotes", store)] {
            expectEqual(text.isEmpty, false, "专辑简介契约: 读到 \(name).swift")
        }
        expectEqual(sourceHas(view, "if fields && controller.expandedTrackInfoShowsAlbum && !controller.usesInlineHeader {\n                trackInfoAlbumLine"), true,
                    "分行布局保留「显示专辑」和专辑简介，合并顶行只显示歌名和歌手")
        expectEqual(view.contains("tappable: !playback.album.isEmpty || !playback.youtubeMusicAlbum.isEmpty) { controller.toggleEditorial(.album) }"),
                    true,
                    "专辑简介契约: 灵动岛展开态点专辑名开 / 关浮框")
        expectEqual(view.contains("tappable: !playback.artist.isEmpty) { controller.toggleEditorial(.artist) }"), true,
                    "歌手简介契约: 灵动岛展开态点歌手名开 / 关浮框")
        expectEqual(view.contains("NotchEditorialLine(kind: .song, text: metadataText(.title), tint: accentOrWhite,")
                    && view.contains("tappable: !playback.title.isEmpty && radioTalkStation == nil) { controller.toggleEditorial(.song) }"), true,
                    "歌曲简介契约: 灵动岛展开态点歌名开 / 关浮框,电台口白(这一行是台名)时不接")
        expectEqual(view.contains(".accessibilityLabel(kind.openHint)"), true,
                    "歌曲简介契约: 灵动岛那三行的读屏标签按类型给(不是专辑就当歌手的二选一)")
        expectEqual(view.contains("let clickable = tappable && !text.isEmpty && store.card(kind) != nil"), true,
                    "简介契约: 灵动岛的歌手名 / 专辑名只在这首有对应简介时可点")
        expectEqual(controller.contains("let expanded = ((cardHovered && !hoverSuppressedUntilLeave) || editorialHovered) && !touch.isActive"), true,
                    "简介契约: 指针停在浮框上时卡片不收")
        expectEqual(controller.contains("NotchEditorialPanel.shared.close(ifOwner: window)"), true,
                    "简介契约: 卡片收起就关浮框,不单独留在屏幕上")
        let panelSrc = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI/NotchEditorialPanel.swift"), encoding: .utf8)) ?? ""
        expectEqual(panelSrc.contains("guard event.window !== self.panel else { return }"), true,
                    "简介契约: 点灵动岛任何地方都关浮框,只有点浮框自己不关")
        expectEqual(panelSrc.contains("if closed.kind == card.kind, Date().timeIntervalSince(closed.at) < Self.clickWindow { return }"), true,
                    "简介契约: 再点同一个专辑名 / 歌手名 = 关(按下已经关掉,松手不重开)")
        expectEqual(panelSrc.contains("if event.timestamp != eventTime { MainActor.assumeIsolated { self?.forgetOwnerClick() } }"), true,
                    "简介契约: 那笔记录只对这一下点击有效(先点空白、再点专辑名要能重新打开)")
        expectEqual(controller.contains("map { visible, album, artist, title in visible && (album || artist || title) }"), true,
                    "简介契约: 灵动岛开着、头部画歌名、歌手名或专辑名时才登记预取")
        expectEqual(stage.contains("func toggleEditorial(_ kind: EditorialCard.Kind) {}"), true,
                    "专辑简介契约: 编辑台预览里是空实现,不从预览弹真浮框")
        expectEqual(controller.contains("NotchEditorialPanel.shared.toggle(card: card, cardFrame: frame, owner: window)"), true,
                    "专辑简介契约: 真窗口按卡片在屏幕上的位置打开浮框")
        expectEqual(sourceHas(window, "if editorial.album != nil {\n                MoreMenuRow(title: L10n.t(\"显示专辑简介\"))"), true,
                    "专辑简介契约: 歌词窗口「⋯」菜单只在这首有专辑简介时出现「显示专辑简介」")
        expectEqual(sourceHas(window, "if editorial.artist != nil {\n                MoreMenuRow(title: L10n.t(\"显示歌手简介\"))"), true,
                    "歌手简介契约: 歌词窗口「⋯」菜单只在这首有歌手简介时出现「显示歌手简介」")
        expectEqual(sourceHas(window, "if editorial.song != nil {\n                MoreMenuRow(title: L10n.t(\"显示歌曲简介\")) {\n                    closeMoreMenu()\n                    openEditorialPanel(.song)"), true,
                    "歌曲简介契约: 歌词窗口「⋯」菜单只在这首有歌曲简介时出现「显示歌曲简介」")
        expectEqual(window.contains("EditorialLinkText(text: displayTitle, available: songNotes,")
                    && window.contains(".allowsHitTesting(songNotes)")
                    && window.contains("editorial.song != nil && !playback.isCurrentTrackAdBreak && radioTalkStation == nil"), true,
                    "歌曲简介契约: 歌词窗口点歌名看歌曲简介;没有简介、广告、电台口白时歌名照旧不接鼠标")
        expectEqual(window.contains("part.field == .title && radioTalkStation == nil ? .song : nil"), true,
                    "歌曲简介契约: 迷你尺寸顶部的歌名也能点开歌曲简介,电台口白(台名)时不接")
        expectEqual(window.contains(".onTapGesture { if available { action() } }")
                    && window.contains("EditorialLinkText(text: text, available: editorial.card(kind) != nil,"), true,
                    "简介契约: 歌词窗口「歌手 — 专辑」两段各自只在有对应简介时接点击")
        expectEqual(window.components(separatedBy: "EditorialLinkText(text:").count - 1, 3,
                    "简介契约: 完整布局的歌名、「歌手 — 专辑」与迷你顶部都用同一个可点文字组件(悬停手形光标 + 下划线)")
        expectEqual(window.contains("NSCursor.pointingHand.push()") && window.contains("NSCursor.pop()")
                    && sourceHas(window, ".onDisappear {\n                if cursorPushed {"), true,
                    "简介契约: 手形光标成对 push / pop,视图消失时也还回去")
        expectEqual(window.contains("miniHeaderPart(lines[i][j], color: color)")
                    && window.contains(".popover(isPresented: Binding(get: { miniEditorialKind != nil },"), true,
                    "简介契约: 迷你尺寸顶部的歌手 / 专辑也能点开简介")
        expectEqual(window.contains("editorialSegment(playback.displayArtist, kind: .artist)")
                    && window.contains("editorialSegment(playback.displayAlbum, kind: .album)"), true,
                    "简介契约: 歌词窗口点歌手看歌手简介、点专辑看专辑简介")
        expectEqual(window.components(separatedBy: "EditorialNotesStore.shared.retain()").count - 1 == 1
                    && window.components(separatedBy: "EditorialNotesStore.shared.release()").count - 1 == 1
                    && sourceHas(window, "guard !previewMode, closedContent.windowAppeared() else { return }")
                    && sourceHas(window, "guard !previewMode, closedContent.windowDisappeared() else { return }"), true,
                    "专辑简介契约: 歌词窗口开着才预取,设置页预览不算")
        expectEqual(store.components(separatedBy: "AlbumEditorialNotes.fetchAlbumPage(").count - 1, 1,
                    "简介契约: 专辑页只有一处发请求")
        expectEqual(sourceHas(store, "album = nil\n            fallback(.album, track)\n            resolveArtistFromSiblings(track)"), true,
                    "歌手简介契约: 这首没有 Apple 链接时,专辑退兜底(网易云 / Last.fm)、歌手从同歌手的别的专辑页找")
        expectEqual(store.contains("Timer") || store.contains("Task.sleep"), false,
                    "专辑简介契约: 只在换歌 / 消费方来要时取,不轮询")
        expectEqual(store.contains("guard demand > 0, !track.title.isEmpty else {"), true,
                    "专辑简介契约: 没有消费方挂着时一个请求都不发")
        expectEqual(["album", "artist", "song"].allSatisfy {
                        store.contains("private(set) var \($0): EditorialCard? { didSet { scheduleAnnounce() } }")
                    } && store.contains("guard now != announced else { return }"), true,
                    "简介契约: 三张卡终值跟上次广播时一样就不发变更,重查原样填回时歌词窗口、菜单栏面板不跟着重算(18 章决策 81)")
        expectEqual(store.components(separatedBy: "guard self.currentKey == track.key else { return self.refreshCurrent() }").count - 1, 16,
                    "简介契约: 专辑页 / 同歌手专辑页 / 歌手页 / 歌手出生日期与类型的补问 / Last.fm / 网易云歌手介绍 / 网易云专辑介绍 / QQ 歌曲简介 / 汽水 / 酷狗专辑与歌手介绍 / Spotify 歌手简介 / 酷我 id 与介绍 / YouTube Music 歌手介绍(问通、问不通各一处)回来时已经换歌,都按当前曲目重查(同专辑连切时新歌不会整首拿不到)")
        expectEqual(sourceHas(store, "guard self.currentKey == track.key else { return self.refreshCurrent() }\n            self.artist = card"), true,
                    "简介契约: 歌手页回来时已经换歌,同样按当前曲目重查")
        expectEqual(store.contains("appleAlbumRefs(forArtist: track.artist, limit: 3)")
                    && store.contains("return self.trySiblings(refs.dropFirst(), name: name, track: track)"), true,
                    "简介契约: 同歌手的别的专辑最多试 3 张,对不上换下一张")
        expectEqual(sourceHas(store, "case .failed:\n                return\n            }\n            self.albumPages[ref.id] = .some(fetched)"), true,
                    "简介契约: 失败不记(下次再试),取到和都 404 都记")
    }

    // ---- 藏着的那一层歌词行不重画(源码契约) ----
    // 灵动岛的稳态 / 展开两份歌词行常驻、靠透明度轮流显示;藏着的那份换句时不该照样重画位图、重装动画。
    do {
        let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        let row = (try? String(contentsOf: ui.appendingPathComponent("OverlayScrollingLyricRow.swift"),
                               encoding: .utf8)) ?? ""
        expectEqual(row.contains("@Environment(\\.notchCardLayerActive) private var layerActive"), true,
                    "隐藏层契约: 共用歌词行把「这一层显示着没有」当输入读(翻回 true 才会重新 updateNSView)")
        expectEqual(sourceHas(row, "guard layerActive else { return }\n        view.apply(spec: spec, nowMs: nowMs())"), true,
                    "隐藏层契约: 藏着时不调 apply(不重画位图、不装动画)")
    }

    // ---- 自画图标:灵动岛、触控栏两枚(系统符号里没有,`SurfaceGlyph`) ----
    //
    // 灵动岛那一格、设置页开关卡、右键菜单那一项都从 SurfaceGlyph 取名字;按名字画图标的几处(面板格子、快捷设置
    // 头部、两种设置行、菜单项)都先认自画的名字。哪一处还拿 Image(systemName:) 画,那一枚就是空白,不报错。
    do {
        let appDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func read(_ rel: String) -> String {
            (try? String(contentsOfFile: appDir.appendingPathComponent(rel).path, encoding: .utf8)) ?? ""
        }
        let glyph = read("UI/SurfaceGlyph.swift")
        let quick = read("MenuBar/MenuBarPanelQuickSettings.swift")
        let panel = read("MenuBar/MenuBarPanel.swift")
        let menu = read("MenuBar/MenuBarStatusMenu.swift")
        let settingsView = read("SettingsView.swift")
        let design = read("Settings/SettingsDesignSystem.swift")
        expectEqual(glyph.contains("case notch = \"lyrimuse.notch\"")
                        && glyph.contains("case touchBar = \"lyrimuse.touchbar\""), true,
                    "自画图标: 灵动岛、触控栏两枚在 SurfaceGlyph 里")
        // SwiftUI 里用它自己的形状拼:把菜单用的那张模板图塞进 Image(nsImage:),着色比旁边的系统符号暗一截。
        // 判的是调用(冒号后带参数),写理由的注释里也出现这个名字。
        expectEqual(glyph.contains("SurfaceGlyphView(glyph: glyph, size: size, weight: weight)")
                        && !glyph.contains("Image(nsImage: "), true,
                    "自画图标: SwiftUI 里按共用几何拼形状,不用模板图")
        // 实心的药丸、长条画成圆头粗线描边:磨砂底上 SwiftUI 的实心填充比描边、系统符号浅一截。
        expectEqual(glyph.contains("RoundBar(rect: layout.island)") && glyph.contains("RoundBar(rect: layout.bar)")
                        && !glyph.contains(" Capsule()\n"), true,
                    "自画图标: 药丸、长条用描边画,不用 Capsule 填充")
        expectEqual(quick.contains("case .notch: return SurfaceGlyph.notch.rawValue")
                        && settingsView.contains("icon: SurfaceGlyph.notch.rawValue")
                        && menu.contains("symbol: SurfaceGlyph.notch.rawValue"), true,
                    "自画图标: 灵动岛那一格、设置页开关卡、右键菜单那一项都用自画的灵动岛图标")
        expectEqual(panel.contains("SymbolImage(name: symbol, size: glyph, weight: .semibold)")
                        && quick.contains("SymbolImage(name: target.symbolName, size: 12, weight: .semibold)")
                        && menu.contains("item.image = NSImage.symbol(named: symbol, pointSize: 14, weight: .regular)"), true,
                    "自画图标: 面板格子、快捷设置头部、菜单项都按名字认自画图标")
        expectEqual(design.components(separatedBy: "SymbolImage(name: icon, size: 13)").count - 1, 3,
                    "自画图标: SettingsRow、SettingsRawRow、SettingsDisclosureRow 三种设置行都按名字认自画图标")
        expectEqual(design.contains("Image(systemName: icon)") || quick.contains("Image(systemName: target.symbolName)")
                        || menu.contains("NSImage(systemSymbolName: symbol"), false,
                    "自画图标: 设置行、快捷设置头部、菜单项不再直接拿符号名画系统符号")
    }

    // ---- 按音量键时提示:关着时音量横幅只弹灵动岛自己调的(NotchVolumeBannerPolicy) ----
    do {
        expectEqual([NotchVolumeBannerPolicy.shows(forVolumeKeys: true, sinceOwnAdjust: nil, soundPanelOpen: false),
                     NotchVolumeBannerPolicy.shows(forVolumeKeys: true, sinceOwnAdjust: 30, soundPanelOpen: false)], [true, true],
                    "音量键提示: 开着时音量怎么变的都弹")
        let window = NotchVolumeBannerPolicy.ownAdjustWindow
        expectEqual([nil, 0.05, window - 0.01, window, 5, -1].map {
            NotchVolumeBannerPolicy.shows(forVolumeKeys: false, sinceOwnAdjust: $0, soundPanelOpen: false)
        },
                    [false, true, true, false, false, false],
                    "音量键提示: 关着时只认灵动岛刚写过音量的那一下,没写过、隔久了、时钟倒退都不弹")
        expectEqual([NotchVolumeBannerPolicy.shows(forVolumeKeys: true, sinceOwnAdjust: 0.05, soundPanelOpen: true),
                     NotchVolumeBannerPolicy.shows(forVolumeKeys: false, sinceOwnAdjust: 0.05, soundPanelOpen: true)], [false, false],
                    "音量键提示: 声音面板开着时一律不弹,滑杆已经跟着变")
        let appDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func app(_ n: String) -> String {
            (try? String(contentsOf: appDir.appendingPathComponent(n), encoding: .utf8)) ?? ""
        }
        let volume = app("Settings/VolumeMonitor.swift")
        let adjust = sourceBody("static func adjust(by delta: Float, at now: Date)", in: volume)
        expectEqual([sourceHas(adjust, "var off = UInt32(0)\nnoteOwnAdjust()\nAudioObjectSetPropertyData(device, &mute"),
                     sourceHas(adjust, "guard next != value else { return }\nnoteOwnAdjust()\nlet status = AudioObjectSetPropertyData("),
                     sourceHas(volume, "shared.start { volume, muted in\n// 回调时现读设置(不是 Combine sink,读到的就是当前值)。\nguard NotchVolumeBannerPolicy.shows(\nforVolumeKeys: AppSettings.shared.notchVolumeBannerForVolumeKeys,\nsinceOwnAdjust: SystemVolumeIO.lastOwnAdjustAt.map { Date().timeIntervalSince($0) },\nsoundPanelOpen: NotchSoundPanelWindow.shared.isOpen) else { return }")],
                    [true, true, true],
                    "音量键提示: 写音量和解除静音之前都记下时刻,横幅弹之前按设置和这个时刻判")
        let rows = app("UI/NotchSettingsRows.swift")
        expectEqual(rows.contains("settings.notchVolumeBannerForVolumeKeys = AppSettings.defaultNotchVolumeBannerForVolumeKeys"), true,
                    "音量键提示: 进「恢复默认」")
    }

    // ---- 触控板手势:左右滑切歌、上下滑调音量(NotchScrollGesture) ----
    do {
        // 自然滚动开着时 scrollingDelta 跟手指同向:手指往左 dx < 0。
        var g = NotchScrollGesture()
        expectEqual(g.feed(dx: 0, dy: 0, phase: .began, invertedFromDevice: true), nil, "手势: 刚放上手指不动作")
        expectEqual(g.feed(dx: -10, dy: 0, phase: .changed, invertedFromDevice: true), nil, "手势: 没过切歌距离不切")
        expectEqual(g.feed(dx: -35, dy: 0, phase: .changed, invertedFromDevice: true), .nextTrack, "手势: 手指往左滑够了切下一首")
        expectEqual(g.feed(dx: -80, dy: 0, phase: .changed, invertedFromDevice: true), nil, "手势: 一次滑动只切一首")
        expectEqual(g.feed(dx: 0, dy: 0, phase: .ended, invertedFromDevice: true), nil, "手势: 抬手不动作")
        _ = g.feed(dx: 0, dy: 0, phase: .began, invertedFromDevice: true)
        expectEqual(g.feed(dx: 50, dy: 0, phase: .changed, invertedFromDevice: true), .previousTrack,
                    "手势: 下一次滑动重新计,手指往右是上一首")
        // 自然滚动关着:scrollingDelta 跟手指反向,手指往左 dx > 0,照样是下一首。
        var off = NotchScrollGesture()
        _ = off.feed(dx: 0, dy: 0, phase: .began, invertedFromDevice: false)
        expectEqual(off.feed(dx: 45, dy: 0, phase: .changed, invertedFromDevice: false), .nextTrack,
                    "手势: 关了自然滚动,手指往左仍是下一首")
        // 上下滑:手指往上(自然滚动下 dy < 0)调大。
        var v = NotchScrollGesture()
        _ = v.feed(dx: 0, dy: 0, phase: .began, invertedFromDevice: true)
        expectEqual(v.feed(dx: 0, dy: -10, phase: .changed, invertedFromDevice: true), .volume(10 * NotchScrollGesture.volumePerPoint),
                    "手势: 手指往上调大音量,按位移连续调")
        expectEqual(v.feed(dx: 0, dy: 5, phase: .changed, invertedFromDevice: true), .volume(-5 * NotchScrollGesture.volumePerPoint),
                    "手势: 往回滑调小")
        expectEqual(v.feed(dx: -100, dy: 0, phase: .changed, invertedFromDevice: true), nil,
                    "手势: 认成上下滑之后,横向位移不切歌")
        // 斜着滑:前几 pt 里哪个方向位移大就是哪个。
        var d = NotchScrollGesture()
        _ = d.feed(dx: 0, dy: 0, phase: .began, invertedFromDevice: true)
        expectEqual(d.feed(dx: -5, dy: -2, phase: .changed, invertedFromDevice: true), nil, "手势: 没过认方向的距离先不动")
        expectEqual(d.feed(dx: -4, dy: -1, phase: .changed, invertedFromDevice: true), nil, "手势: 认成左右滑、还没到切歌距离")
        expectEqual(d.feed(dx: 0, dy: -30, phase: .changed, invertedFromDevice: true), nil, "手势: 认成左右滑之后,纵向位移不调音量")
        expectEqual(d.feed(dx: -35, dy: 0, phase: .changed, invertedFromDevice: true), .nextTrack,
                    "手势: 认方向前的横向位移也算进切歌距离")
        // 中途作废(换歌那一下没曲目、指针离开卡片)之后剩下的位移不算,等下一个 began:一次快速滑动不会连切两首。
        var inv = NotchScrollGesture()
        _ = inv.feed(dx: 0, dy: 0, phase: .began, invertedFromDevice: true)
        expectEqual(inv.feed(dx: -45, dy: 0, phase: .changed, invertedFromDevice: true), .nextTrack, "手势作废: 先切一首")
        inv.invalidate()
        expectEqual(inv.feed(dx: -60, dy: 0, phase: .changed, invertedFromDevice: true), nil, "手势作废: 作废后剩下的位移不再切")
        expectEqual(inv.feed(dx: 0, dy: -20, phase: .changed, invertedFromDevice: true), nil, "手势作废: 也不调音量")
        _ = inv.feed(dx: 0, dy: 0, phase: .began, invertedFromDevice: true)
        expectEqual(inv.feed(dx: -45, dy: 0, phase: .changed, invertedFromDevice: true), .nextTrack, "手势作废: 下一次 began 照常认")
        var noBegin = NotchScrollGesture()
        expectEqual(noBegin.feed(dx: -60, dy: 0, phase: .changed, invertedFromDevice: true), nil, "手势: 没见过 began 的滑动不认")
        // 惯性余势不算。
        var m = NotchScrollGesture()
        _ = m.feed(dx: 0, dy: 0, phase: .began, invertedFromDevice: true)
        _ = m.feed(dx: 0, dy: 0, phase: .ended, invertedFromDevice: true)
        expectEqual(m.feed(dx: -200, dy: 0, phase: .momentum, invertedFromDevice: true), nil, "手势: 惯性阶段不切歌")
        expectEqual(m.feed(dx: 0, dy: -200, phase: .momentum, invertedFromDevice: true), nil, "手势: 惯性阶段不调音量")
        // 鼠标滚轮:一格一档调音量,不切歌。
        var w = NotchScrollGesture()
        expectEqual(w.feed(dx: 0, dy: -3, phase: .none, invertedFromDevice: true), .volume(NotchScrollGesture.wheelStep), "手势: 滚轮往上一格调大一档")
        expectEqual(w.feed(dx: 0, dy: 1, phase: .none, invertedFromDevice: false), .volume(NotchScrollGesture.wheelStep),
                    "手势: 关了自然滚动,滚轮往上仍是调大")
        expectEqual(w.feed(dx: 6, dy: 0, phase: .none, invertedFromDevice: true), nil, "手势: 滚轮横向不切歌")
        expectEqual(w.feed(dx: 0, dy: -2, phase: .none, invertedFromDevice: true, preciseDeltas: true),
                    .volume(2 * NotchScrollGesture.volumePerPoint), "手势: 带精确位移的滚动(平滑滚动鼠标)按位移调,不按一格一档")
    }

    // ---- 灵动岛五项(手势、输出设备、耳朵新模块、进度线、临时展开)的接线 ----
    do {
        let uiDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        func src(_ n: String) -> String { (try? String(contentsOf: uiDir.appendingPathComponent(n), encoding: .utf8)) ?? "" }
        func app(_ n: String) -> String {
            (try? String(contentsOf: uiDir.deletingLastPathComponent().appendingPathComponent(n), encoding: .utf8)) ?? ""
        }
        let v = notchCardSource(src), ctrl = src("NotchLyricsWindowController.swift")
        let stage = notchStageSource(src), window = src("NotchLyricsWindow.swift")
        let audio = app("AudioOutputDevices.swift"), delegate = app("AppDelegate.swift")
        let runner = app("Settings/LyrimuseActionRunner.swift")
        expectEqual(sourceHas(sourceBody("override func sendEvent(", in: window), "if event.type == .scrollWheel { onScrollWheel?(event) }\nswitch event.type {")
                    && sourceHas(sourceBody("override func sendEvent(", in: window), "default:\nbreak\n}\nsuper.sendEvent(event)")
                    && ctrl.contains("panel.onScrollWheel = { [weak self] event in self?.handleScrollWheel(event) }"), true,
                    "灵动岛五项: 窗口把滚动事件交给控制器,照常往下发")
        expectEqual(sourceHas(ctrl, "let point = event.window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? NSEvent.mouseLocation")
                    && sourceHas(ctrl, "guard AppSettings.shared.notchGestures, hasTrack, passThroughHit(at: point)?.region == .card else {\n scrollGesture.invalidate()"),
                    true, "灵动岛五项: 手势关着、没有曲目、事件不落在卡片上时不认,这一次滑动作废;位置取事件自己带的")

        // 「悬浮淡化」开着时稳态顶行以下那一截只显示、不接指针:视图按区域分流,控制器切窗口穿透,淡化挂在 layer 上、只在穿透期间存在。
        let root = src("NotchWindowRoot.swift"), pass = src("NotchLyricRowPassThrough.swift")
        expectEqual(sourceHas(root, "updateHover(inside: region == .card, point: point)\n if region == .passThrough { controller.beginLyricPassThrough() }"),
                    true, "歌词行穿透: 视图只把接指针的部分算进卡片,落在只显示那一截交给控制器")
        expectEqual(sourceHas(ctrl, "!fadesLyricRowOnHover || isExpanded || !hasTrack || isAdBreakNow || touch.isActive ? nil : contentTopInset"), true,
                    "歌词行穿透: 开关关着、展开态、没有曲目、广告、正用手指时整张卡都接指针")
        expectEqual(sourceHas(ctrl, "self?.fadesLyricRowOnHover = fades\n if !fades { self?.passThrough?.end() }"), true,
                    "歌词行穿透: 关掉开关时立刻退出穿透")
        expectEqual(app("Settings/AppSettings.swift").contains("static let defaultNotchFadeLyricRowOnHover = false"), true,
                    "歌词行穿透: 「悬浮淡化」默认关")
        expectEqual(sourceHas(sourceBody("func begin()", in: pass), "window.ignoresMouseEvents = true")
                        && sourceHas(sourceBody("func begin()", in: pass), "installMonitors()"), true,
                    "歌词行穿透: 进来时整扇窗穿透、装监听")
        // ignoresMouseEvents 设过 true 再设回 false,整扇窗连透明处都接点击:穿透结束后按指针位置显式管,别设回 false(05 章决策 126)。
        expectEqual([pass.contains("ignoresMouseEvents = false"),
                     sourceHas(sourceBody("func end()", in: pass), "managesHitTesting = true\n syncHitTesting()"),
                     sourceHas(sourceBody("private func syncHitTesting()", in: pass), "let ignores = hit.region == .outside"),
                     sourceHas(sourceBody("private func syncHitTesting()", in: pass), "if hit.region == .passThrough, hit.bandTop != nil {\n begin()"),
                     sourceHas(sourceBody("func stop()", in: pass), "end()\n cancelRenewal()\n removeMonitors()"),
                     sourceHas(ctrl, "passThrough?.stop()\n passThrough = nil")],
                    [false, true, true, true, true, true],
                    "歌词行穿透: 离开后不把整扇窗设回接点击,改按指针位置收放(卡片上收、透明区放、只显示那一截转去穿透);窗口收掉才卸监听")
        expectEqual(sourceHas(sourceBody("func end()", in: pass), "debugPointer = nil"), true,
                    "歌词行穿透: 穿透结束时清掉模拟的指针,下次真指针进来不再按它判")
        expectEqual(sourceHas(sourceBody("private func animateBand(", in: pass), "CATransaction.setDisableActions(true)"), true,
                    "歌词行穿透: 淡化只走显式动画,关掉独立 layer 改模型值自带的隐式动画")
        expectEqual(sourceHas(sourceBody("private func fade(bandTop: CGFloat, cardTop: CGFloat)", in: pass),
                              "let applied = appliedMaskGeometry, applied == geometry")
                    && sourceHas(sourceBody("private func fade(bandTop: CGFloat, cardTop: CGFloat)", in: pass),
                                 "appliedMaskGeometry = geometry"), true,
                    "歌词行穿透: 4Hz 兜底每拍进来时几何与状态没变就跳过,不白发一次遮罩几何、白让 WindowServer 重合成")
        expectEqual(sourceHas(sourceBody("private func installMask(on layer: CALayer)", in: pass), "layer.mask = container")
                        && !root.contains(".mask"), true,
                    "歌词行穿透: 淡化只在穿透期间挂在 layer 上,SwiftUI 里不常驻遮罩")
        expectEqual(sourceHas(sourceBody("private func resetHoverAfterHide()", in: ctrl), "passThrough?.suspend()")
                        && sourceHas(sourceBody("func suspend()", in: pass), "isSuspended = true\nend()\ncancelRenewal()\nremoveMonitors()")
                        && sourceHas(sourceBody("private func removeMonitors()", in: pass), "monitors.forEach(NSEvent.removeMonitor)\nmonitors.removeAll()")
                        && sourceHas(sourceBody("func refresh()", in: pass), "if managesHitTesting, window?.isVisible == true { installMonitors() }"), true,
                    "歌词行穿透: 窗口收起时退出穿透、卸掉全局指针监听,重新露面再装回来")
        // 分界从窗口顶边量:悬空圆角岛的卡片往下让了一截,顶行高之外要加上它。
        for flipped in [true, false] {
            let split = NotchPassThroughFade.split(size: CGSize(width: 500, height: 300), lineTop: 2.5 + 40, flipped: flipped)
            expectEqual([split.top.minY, split.top.height, split.band.minY, split.band.height, split.top.width, split.band.width],
                        flipped ? [0, 42.5, 42.5, 257.5, 500, 500] : [257.5, 42.5, 0, 257.5, 500, 500],
                        "歌词行穿透: 淡化的分界在卡片顶边那一截加顶行高处,两块正好铺满(\(flipped))")
        }
        expectEqual([sourceHas(pass, "lineTop: cardTop + bandTop)"), sourceHas(pass, "fade(bandTop: bandTop, cardTop: hit.cardTop)"),
                     sourceHas(ctrl, "bandTop: top, cardTop: island.topMargin)")], [true, true, true],
                    "歌词行穿透: 卡片离窗口顶边的那一截算进分界,也算进「几何变没变」")
        // 指针停在歌词行上时挂起:`end()` 末尾的对账、卡片尺寸变化的复查、视图报的悬停都不许把穿透和定时器又拉起来。
        expectEqual([sourceHas(sourceBody("func begin()", in: pass), "guard !isActive, !isSuspended, let window else { return }"),
                     sourceHas(sourceBody("func refresh()", in: pass), "guard !isSuspended else { return }\nif managesHitTesting"),
                     sourceHas(sourceBody("private func syncHitTesting()", in: pass), "guard managesHitTesting, !isActive, !isSuspended, let window else"),
                     sourceHas(sourceBody("func stop()", in: pass), "isSuspended = true\nend()"),
                     sourceHas(sourceBody("func resume()", in: pass), "isSuspended = false\nrefresh()"),
                     sourceHas(ctrl, "if isSurfaceVisible { passThrough?.resume() }"),
                     pass.components(separatedBy: "isSuspended = false").count == 3],
                    Array(repeating: true, count: 7),
                    "歌词行穿透: 挂起后不会自己又进穿透,只有重新看得见、重新上屏才恢复(05 章决策 224)")
        let surfaceBody = sourceBody("private func applySurfaceVisible(_ visible: Bool) {", in: ctrl)
        expectEqual([sourceHas(surfaceBody, "if visible {\n passThrough?.resume()\n } else {\n resetHoverAfterHide()\n }"),
                     sourceHas(surfaceBody, "let visible = (pinnedScreenID == nil ? Self.debugSurfaceVisible : nil) ?? visible\n guard isSurfaceVisible != visible else { return }"),
                     sourceHas(ctrl, "\"pointerMonitors\": passThrough?.monitorsInstalled ?? false, \"surfaceVisible\": isSurfaceVisible,")],
                    [true, true, true],
                    "歌词行穿透: 锁屏 / 屏保 / 熄屏回来(窗口一直在屏上、不经 orderFront)也把指针监听装回来、按此刻指针对一次;debug/notch-occlusion 造这一来一回,debug/state 报监听装没装(05 章决策 185)")
        expectEqual(ctrl.contains("LyrimuseActionRunner.perform(.nextTrackHotkey)")
                    && ctrl.contains("VolumeMonitor.adjustSystemVolume(by: delta)"), true,
                    "灵动岛五项: 切歌走快捷键那一条(先查自动化权限),音量调的是系统音量")
        expectEqual(delegate.contains("VolumeMonitor.apply(enabled: notchEnabled)\n                    OutputDeviceAnnouncer.apply(enabled: notchEnabled)"),
                    true, "灵动岛五项: 输出设备横幅跟音量横幅一起跟着灵动岛总开关启停")
        expectEqual(audio.contains("monitor.$defaultID.removeDuplicates().dropFirst()"), true,
                    "灵动岛五项: 只报换了设备,不报开始监听时那一台")
        expectEqual(v.contains("var showsBannerStrip: Bool { cardLayout.showsBannerStrip }")
                    && ctrl.contains("lastAppliedShouldShow == true && !isVanished && !isCollapsed && hasTrack\n"), true,
                    "灵动岛五项: 关着歌词行时横幅画在卡片多长的那一截里,快捷键回声随之落在灵动岛上")
        expectEqual(ctrl.contains("if active { self.clearTrackDrop() }")
                    && ctrl.contains("&& !isCollapsed && !isExpanded && milestone == nil && !alertHold && !transientBannerActive"), true,
                    "灵动岛五项: 横幅一出来换歌歌名条让开,横幅在时歌名不掉")
        expectEqual(ctrl.contains("preciseDeltas: event.hasPreciseScrollingDeltas"), true, "灵动岛五项: 平滑滚动鼠标按位移调音量")
        expectEqual(ctrl.contains("if event.phase.isEmpty, event.momentumPhase.isEmpty, !cardHovered { return }"), true,
                    "灵动岛五项: 鼠标滚轮要指针真的移到过卡片上才调音量")
        let volume = app("Settings/VolumeMonitor.swift")
        expectEqual(volume.contains("if let burst = adjustBurst, burst.device == device, now.timeIntervalSince(burst.at) < 0.4 {")
                    && volume.contains("adjustBurst = (device, next, now)"), true,
                    "灵动岛五项: 一次滑动里音量在上一次写下的目标上累加,不每次重读设备(粗分档设备慢滑会不动)")
        let ears = app("UI/NotchEarExtras.swift")
        expectEqual(ears.contains(".task(id: \"\\(artist)|\\(title)|\\(hub.currentService?.rawValue ?? \"\")|\\(hub.nowPlayingIsSpoken)\") {\n            try? await Task.sleep(for: .milliseconds(300))"), true,
                    "灵动岛五项: 收听次数耳朵换歌放稳 0.3 秒再取数")
        expectEqual(ears.contains(".id(\"\\(trackKey)|\\(sourceKey ?? \"\")\")"), true,
                    "灵动岛五项: 播放器耳朵按来源刷新,不只按曲目")
        expectEqual(v.contains("if !isIdleNoTrack, !playback.isCurrentTrackAdBreak, radioTalkStation == nil {\n                NotchEarPlayCount("), true,
                    "灵动岛五项: 电台口白期间不显示收听次数")
        expectEqual(v.components(separatedBy: "durationMs: ProgressAnchor.shownDurationMs(anchor: playback.anchor,").count == 3
                    && !v.contains("playback.anchor?.durationMs).flatMap"), true,
                    "灵动岛五项: 进度线两档都用在放那一版的时长(05 章决策 186)")
        expectEqual(v.contains("showsProgressLine: showsProgressLine,")
                    && v.contains("var showsBottomProgressLine: Bool { cardLayout.showsBottomProgressLine }"), true,
                    "灵动岛五项: 进度线只在没展开时画,关着歌词行时卡片为它多长一截")
        expectEqual(sourceHas(v, "if controller.showsProgressLine && controller.progressLineStyle == .bottom {\n let shows = controller.showsBottomProgressLine")
                    && sourceHas(v, "active: surfaceVisible && shows, outline: controller.cardOutline)")
                    && sourceHas(v, ".animation(NotchProgressLine.fade(showing: shows, reduceMotion: reduceMotion)) {\n $0.opacity(shows ? 1 : 0)\n }")
                    && !v.contains("if controller.showsBottomProgressLine {"), true,
                    "进度线: 开着时常驻、只切透明度,藏着时停表")
        let progressLine = src("NotchProgressLine.swift")
        expectEqual(sourceHas(v, "if controller.showsProgressLine && controller.progressLineStyle == .ears {\n let shows = controller.showsEarProgressLine")
                    && sourceHas(v, "active: surfaceVisible && shows, outline: controller.cardOutline,\n notchWidth: controller.notchWidth,")
                    && sourceHas(v, "cardSize: CGSize(width: controller.cardWidth, height: controller.cardHeight),\n notchOffset: controller.cardOffset)\n .animation(NotchEarProgressLine.fade(showing: shows, reduceMotion: reduceMotion)) {")
                    && sourceHas(progressLine, "var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat> {\n get { AnimatablePair(AnimatablePair(cardSize.width, cardSize.height), notchOffset) }")
                    && sourceHas(v, "let (s, r) = cornerMetrics(in: rect)")
                    && sourceHas(progressLine, "func path(in rect: CGRect) -> Path {\n let path = Self.geometry(size: cardSize, card: card, notchWidth: notchWidth, notchHeight: notchHeight,\n notchOffset: notchOffset, mirrored: mirrored)")
                    && progressLine.contains("let corner = card.cornerMetrics(in: CGRect(origin: .zero, size: size))")
                    && progressLine.contains("TimelineView(NotchEarLineSchedule(interval: NotchProgressLineTiming.interval(durationMs: total, width: length),")
                    && progressLine.components(separatedBy: "TimelineView(").count == 3, true,
                    "进度线耳朵: 卡片尺寸是形状的可动画值、路径按它逐帧算(展开收回跟着外沿走)、肩膀和底角跟卡片外形读同一处、常驻只切透明度、重画间隔按半边长度算")
        expectEqual(sourceHas(progressLine, ".animation(reduceMotion ? nil : .easeInOut(duration: 0.45),\n value: NotchEarProgressMotion.jumpKey(anchor: anchor, now: Date()))")
                    && sourceHas(progressLine, "$0.opacity(paused ? Self.pausedOpacity : 1)")
                    && !progressLine.contains("FrameTimeline(") && !progressLine.contains("repeatForever")
                    && !progressLine.contains("HeadShape")
                    && !progressLine.contains(".addArc(") && !src("NotchCardModifiers.swift").contains(".addArc(")
                    && sourceHas(src("NotchCardModifiers.swift"), "let n = ArcFlattening.segments(radius: radius, sweep: CGFloat(a1 - a0))")
                    && sourceHas(progressLine, ".mask(LinearGradient(colors: [.white.opacity(0.85), .white], startPoint: .top, endPoint: .bottom))\n // 光晕和遮罩先合成一张再交给卡片外形裁剪,同卡片背景(05 章决策 114)。\n .compositingGroup()")
                    && sourceHas(v, "NotchCrossfadeBackdrop(image: image, size: size, overlayOpacity: playback.backdropOverlayOpacity)\n }\n // 先把这几层合成一张再交给卡片外形裁剪")
                    && sourceHas(src("NotchRevealShape.swift"), "let lowRes = displayScale < 1.5")
                    && sourceHas(src("NotchRevealShape.swift"), "content.clipShape(shape)\n .background {\n if lowRes {\n NotchLowResEdgeShadow(shape: shape)")
                    && sourceHas(src("NotchRevealShape.swift"), ".mask(NotchOutsideShape(inner: shape).fill(style: FillStyle(eoFill: true)))")
                    && sourceHas(progressLine, ".stroke(tint, style: StrokeStyle(lineWidth: Self.strokeWidth, lineCap: .round))")
                    && progressLine.components(separatedBy: "value: tint)").count == 3, true,
                    "进度线耳朵动效: 跳进度才滑、暂停变暗、不画线头、换封面时颜色渐变(纯色描边,底边那档同样);卡片外形和线的圆弧自己拆折线,封面背景和线先合成再裁,1x 屏卡片外垫一圈只在外面的柔边")
        expectEqual(v.components(separatedBy: "playingDurationMs: playback.currentDurationMs),").count == 3
                    && v.components(separatedBy: "tint: progressLineTint,").count == 3
                    && sourceHas(v, "private var progressLineTint: Color {\n playback.vividDeepAccent ?? accentOrWhite\n }"), true,
                    "进度线: 底边和耳朵两档都用封面大片那种色相的深色版,没有时退回前景色")
        expectEqual(sourceHas(v, "NotchExpandedLyricList(tint: lyricListTint, bannerTint: accentOrWhite, gate: controller.feedGate,\nsettings: controller.lookSettingsChanges)")
                    && sourceHas(v, ".modifier(NotchCardLayerActive(active: expanded, staggered: staggered, waitsForResize: true))")
                    && sourceHas(v, "if waitsForResize { return curve.delay(Self.resizeSettleDelay) }")
                    && sourceHas(v, ".transformEnvironment(\\.notchCardLayerActive) { $0 = $0 && active }\n // 曲线只套在透明度上")
                    && sourceHas(v, ".animation(fade) { $0.opacity(active ? 1 : 0) }")
                    && !v.contains(".animation(fade, value: active)"), true,
                    "多行歌词: 展开时等卡片长得差不多再淡入,收回时快速淡掉;各块的曲线都只管透明度,位置跟卡片弹簧")
        expectEqual(ctrl.contains("let next = expandedByUser || alertHold || milestoneHold || peekHold"), true,
                    "灵动岛五项: 临时展开是 isExpanded 的一个输入")
        expectEqual(runner.contains("guard AppSettings.shared.notchOverlayEnabled else {")
                    && runner.contains("NotchPeekCenter.shared.toggle()"), true,
                    "灵动岛五项: 灵动岛关着时临时展开只说一句,不替用户打开")
        expectEqual(stage.contains("var transientBannerActive: Bool { false }"), true, "灵动岛五项: 预览不长横幅条")
        expectEqual(v.contains("\"airplayaudio\""), false, "灵动岛五项: 展开态快捷操作里不放输出设备键(只在换设备时闪横幅)")
        expectEqual(stage.contains("settings.notchGestures = AppSettings.defaultNotchGestures")
                    && stage.contains("settings.notchShowsProgressLine = AppSettings.defaultNotchShowsProgressLine")
                    && stage.contains("settings.notchProgressLineStyle = AppSettings.defaultNotchProgressLineStyle"), true,
                    "灵动岛五项: 两个新开关进「恢复默认」")
        let settingsSrc = app("Settings/AppSettings.swift")
        expectEqual(sourceHas(settingsSrc, "case playCount\n    /// 正在放的播放器的图标")
                    && sourceHas(settingsSrc, "case nextLine\n    case none\n}"), true,
                    "灵动岛五项: 耳朵下拉里「不显示」排最后")
        expectEqual(v.contains("case .playCount: return NotchEarPlayCount.minWidth")
                    && v.contains("case .player: return NotchMetrics.earAppIconSide(contentTopInset: contentTopInset)"), true,
                    "灵动岛五项: 收听次数、播放器两个模块不跑马灯,参与宽度下限")
        expectEqual(NotchProgressLineTiming.interval(durationMs: 240_000, width: 200), 0.6, "进度线: 4 分钟的歌、200pt 宽,0.6 秒重画一次")
        expectEqual(NotchProgressLineTiming.interval(durationMs: 10_000, width: 400), 0.25, "进度线: 重画间隔下限 0.25 秒")
        expectEqual(NotchProgressLineTiming.interval(durationMs: 3_600_000, width: 100), 2, "进度线: 重画间隔上限 2 秒")
        expectEqual(NotchProgressLineTiming.interval(durationMs: 0, width: 100), 2, "进度线: 时长未知按上限")
    }

    // ---- 展开态多行歌词 ----
    do {
        expectEqual(M.lyricListFocus(current: nil, scroll: nil, gap: nil), 0, "第一句开唱前预留首行的位置")
        expectEqual(M.lyricListFocus(current: 2, scroll: 2, gap: nil), 2, "只给当前句留大行框")
        expectEqual(M.lyricListFocus(current: 2, scroll: 3, gap: nil), 2, "提前滚动不提前放大下一行")
        expectEqual(M.lyricListFocus(current: 0, scroll: 3, gap: nil), 0, "回跳时以实际播放的句子为准")
        expectEqual(M.lyricListFocus(current: nil, scroll: 2, gap: 2), nil, "间奏由圆点占大行框")
        expectEqual(M.lyricListFocus(current: nil, scroll: nil, gap: -1), 0, "前奏圆点在首句上方")
        let kai24 = NotchTextMetrics(fontSize: 24, mainHeight: 34, secondaryHeight: 21)
        expectEqual(kai24.previewScale * 24, 15, "24pt 正文前后都用 15pt")
        expectEqual([NotchTextMetrics.standard.trackNoteSize, kai24.trackNoteSize,
                     NotchTextMetrics(fontSize: 32, mainHeight: 45, secondaryHeight: 28).trackNoteSize],
                    [10, 17, 22], "音符跟随标题缩放且不抢正文")
        expectEqual(M.lyricListHeight(lineCount: 5, secondaryRow: false, text: kai24), 121, "楷体 24pt 只留一个 30pt 大行框，前后四行各 19pt，行距 3pt")
        let compactBanner = M.lyricListBannerRow(height: 121, secondaryRow: false, text: kai24)
        expectEqual(compactBanner.cover, 22, "横幅只遮住一行预览")
        for points in 11...32 {
            let size = CGFloat(points)
            let main = ceil(size * 1.18)
            let secondary = ceil(NotchLyricRowMetrics.secondaryFontSize(forMain: size) * 1.18)
            let text = NotchTextMetrics(fontSize: size, mainHeight: main, secondaryHeight: secondary)
            let mainSlot = NotchLyricRowMetrics.mainLineHeight(fontSize: size)
            let previewSlot = NotchLyricRowMetrics.secondaryLineHeight(forMain: size)
            let spacing = NotchLyricRowMetrics.lineSpacing
            expectEqual(text.lyricMainHeight + M.lyricListLineSpacing + text.lyricPreviewHeight,
                        NotchLyricRowMetrics.twoLineStackHeight(fontSize: size), "展开与收起的两行总高相同")
            for sub in [false, true] {
                let extra = sub ? spacing + secondary : 0
                let pitch = mainSlot + spacing + extra
                let previewPitch = previewSlot + spacing + extra
                for lines in M.lyricListLineCounts {
                    let h = M.lyricListHeight(lineCount: lines, secondaryRow: sub, text: text)
                    let p = M.lyricListPlacement(height: h, secondaryRow: sub, text: text)
                    let banner = M.lyricListBannerRow(height: h, secondaryRow: sub, text: text)
                    expectEqual(h, pitch + CGFloat(lines - 1) * previewPitch, "当前句前后都是副行字号，预留独立译文，边缘不裁字")
                    expectEqual(p.gapRowHeight, pitch - M.lyricListLineSpacing, "间奏和歌词行框同高")
                    expectEqual(abs(p.activeAnchor * (h - p.gapRowHeight) - CGFloat(lines / 2) * previewPitch) < 0.001, true,
                                "展开字号变化后当前句保持居中")
                    expectEqual(banner.bottomInset, min(spacing, previewPitch - 16), "横幅落在最后一个预览行框内")
                }
            }
        }
        let kai = NotchTextMetrics(fontSize: 22, mainHeight: 30, secondaryHeight: 20)
        expectEqual(M.lyricListHeight(lineCount: 5, secondaryRow: false, text: kai), 115,
                    "楷体 22pt 与收起一致，当前行 28pt，前后各两行 18pt")
        expectEqual(M.trackInfoHeight(showsArtwork: false, showsTitle: true, showsArtist: true, showsAlbum: false),
                    27, "左上角歌名和歌手的高度固定")
        expectEqual(M.lyricListPitch(secondaryRow: false), 18, "多行歌词: 主行 15 + 行距 3")
        expectEqual(M.lyricListPitch(secondaryRow: true), 34, "多行歌词: 带译文 / 读音每行再加 3 + 13")
        expectEqual(M.lyricListHeight(lineCount: 5, secondaryRow: false), 82, "多行歌词: 5 行高 82")
        expectEqual(M.lyricListHeight(lineCount: 3, secondaryRow: false), 50, "多行歌词: 3 行高 50")
        expectEqual(M.lyricListHeight(lineCount: 7, secondaryRow: true), 226, "多行歌词: 7 行带译文高 226")
        expectEqual([3, 5, 7].map { M.lyricListActiveAnchor(lineCount: $0, secondaryRow: false) },
                    [16.0 / 35, 32.0 / 67, 48.0 / 99], "多行歌词: 3 / 5 / 7 行时当前句上面正好 1 / 2 / 3 整行")
        expectEqual(M.lyricListActiveAnchor(lineCount: 3, secondaryRow: true), 32.0 / 67,
                    "多行歌词: 带译文 / 读音时按带小字的行高算")
        let anchor3 = M.lyricListActiveAnchor(lineCount: 3, secondaryRow: false)
        expectEqual(abs((anchor3 * (50 - 15)) - 16) < 1e-9 && M.lyricListEdgeFade == 1.5, true,
                    "多行歌词: 3 行时当前句顶在第 16pt，渐隐只有行距一半")
        expectEqual([0, 4, 6, 100].map(M.clampedLyricListLineCount), [3, 3, 5, 7],
                    "多行歌词: 存下的行数不在 3 / 5 / 7 里时取最近一档,一样近取小的")
        expectEqual(LyricSecondaryLine.allCases.map(\.showsLyricListSecondary), [false, false, true, true],
                    "多行歌词: 副行选译文 / 读音时每句下面跟一行小字,「下一句」不跟")

        // 摆法:格高正好整数行时跟锚位公式一致;格高按带小字定、这首却一句小字都没有时,边上不露半截行。
        for (lines, secondary) in [(3, false), (5, false), (7, false), (3, true), (7, true)] {
            let h = M.lyricListHeight(lineCount: lines, secondaryRow: secondary)
            let p = M.lyricListPlacement(height: h, secondaryRow: secondary)
            let fade = min(0.5, M.lyricListEdgeFade / h)
            expectEqual(abs(p.activeAnchor - M.lyricListActiveAnchor(lineCount: lines, secondaryRow: secondary)) < 1e-9
                        && p.topClear == 0 && abs(p.topOpaque - fade) < 1e-9 && abs(p.bottomOpaque - (1 - fade)) < 1e-9
                        && p.bottomClear == 1, true,
                        "多行歌词: \(lines) 行\(secondary ? "带小字" : "")正好整数行时锚位、渐隐跟原来一样")
        }
        for lines in M.lyricListLineCounts {
            let h = M.lyricListHeight(lineCount: lines, secondaryRow: true)
            let p = M.lyricListPlacement(height: h, secondaryRow: false)
            let pitch = M.lyricListPitch(secondaryRow: false), rowHeight = pitch - M.lyricListLineSpacing
            let preview = M.lyricListPitch(secondaryRow: false, preview: true)
            let currentTop = p.activeAnchor * (h - rowHeight)
            // 从当前句往上下逐行走,露在全透明区外面的必须是整行。
            var partial: [CGFloat] = []
            var visible = 0
            for k in -20...20 {
                let top = currentTop + CGFloat(k) * preview + (k > 0 ? pitch - preview : 0)
                let lineHeight = k == 0 ? rowHeight : preview - M.lyricListLineSpacing
                let bottom = top + lineHeight
                let shownTop = max(top, p.topClear * h), shownBottom = min(bottom, p.bottomClear * h)
                guard shownBottom > shownTop + 1e-6 else { continue }
                if shownBottom - shownTop < lineHeight - 1e-6 { partial.append(top) } else { visible += 1 }
            }
            expectEqual(partial, [], "多行歌词: \(lines) 行的格高、这首没有小字时边上不露半截行")
            expectEqual(visible, 1 + Int((h - pitch) / preview), "多行歌词: \(lines) 行的格高、这首没有小字时放得下几整行就排几行")
        }
        let noSecondary = M.lyricListPlacement(height: 132, secondaryRow: false)
        expectEqual(abs(noSecondary.topClear * 132 - 1) < 1e-9 && abs(noSecondary.activeAnchor * (132 - 15) - 49) < 1e-9, true,
                    "多行歌词: 132pt 高度放一个大行和七个小行，多出的 2pt 上下各留 1pt")
        expectEqual(M.lyricListPlacement(height: 0, secondaryRow: false).activeAnchor, 0, "多行歌词: 还没量到高度时不算锚位")

        // 间奏「•••」停在当前句那一格、开场时第一句停在当前句那一格:按图层列表的排法(上下逐项隔一个行距、锚位对齐
        // `top + a × 高 = a × 视口`)摆出来,露在全透明区外面的每一项(歌词行、「•••」那一排)都必须是整项。
        func cutItems(height h: CGFloat, songSecondary: Bool, placement p: M.LyricListPlacement, gapHeight: CGFloat,
                      intro: Bool) -> [CGFloat] {
            let pitch = M.lyricListPitch(secondaryRow: songSecondary), spacing = M.lyricListLineSpacing
            let rowHeight = pitch - spacing
            let preview = M.lyricListPitch(secondaryRow: songSecondary, preview: true)
            let small = preview - spacing
            var items: [(top: CGFloat, height: CGFloat)] = []
            if intro {
                let first = p.activeAnchor * (h - rowHeight)
                items.append((first - preview, small))
                items.append((first, rowHeight))
                items += (0...20).map { (first + pitch + CGFloat($0) * preview, small) }
            } else {
                let gapTop = p.activeAnchor * (h - gapHeight)
                items.append((gapTop, gapHeight))
                items += (1...20).map { (gapTop - CGFloat($0) * preview, small) }
                items += (0...20).map { (gapTop + gapHeight + spacing + CGFloat($0) * preview, small) }
            }
            return items.compactMap { item in
                let shownTop = max(item.top, p.topClear * h), shownBottom = min(item.top + item.height, p.bottomClear * h)
                guard shownBottom > shownTop + 1e-6 else { return nil }
                return shownBottom - shownTop < item.height - 1e-6 ? item.top : nil
            }
        }
        for lines in M.lyricListLineCounts {
            for (cellSecondary, songSecondary) in [(false, false), (true, true), (true, false)] {
                let h = M.lyricListHeight(lineCount: lines, secondaryRow: cellSecondary)
                let p = M.lyricListPlacement(height: h, secondaryRow: songSecondary)
                let label = "\(lines) 行\(cellSecondary ? "带小字的格高" : "")\(songSecondary ? "、这首带小字" : cellSecondary ? "、这首没有小字" : "")"
                expectEqual(p.gapRowHeight, M.lyricListPitch(secondaryRow: songSecondary) - M.lyricListLineSpacing,
                            "多行歌词: \(label)时「•••」那一排跟一句一样高")
                expectEqual(cutItems(height: h, songSecondary: songSecondary, placement: p, gapHeight: p.gapRowHeight, intro: false),
                            [], "多行歌词: \(label)、间奏里边上不露半截行")
                expectEqual(cutItems(height: h, songSecondary: songSecondary, placement: p, gapHeight: p.gapRowHeight, intro: true),
                            [], "多行歌词: \(label)、开场时边上不露半截行")
            }
        }
        let p3 = M.lyricListPlacement(height: 50, secondaryRow: false)
        expectEqual(cutItems(height: 50, songSecondary: false, placement: p3, gapHeight: 13 * 0.5, intro: false).isEmpty, false,
                    "多行歌词: 「•••」那一排只有半个字号高时,3 行的底边露出下一句的上半截")

        // 这首有没有小字按真有的算:选译文时至少一句带译文,选读音时至少一句带读音或逐词标注。
        func row(roma: String? = nil, translation: String? = nil, groups: Bool = false) -> SyncedLyricLine {
            let words = [SyncedLyricWord(text: "故事", startMs: 0, durationMs: 400)]
            return SyncedLyricLine(romanization: roma, translation: translation, mainText: "故事",
                                   words: groups ? words : nil,
                                   wordGroups: groups ? [SyncedLyricWordGroup(id: 0, words: words, romanization: "gu shi")] : nil,
                                   side: nil)
        }
        let plain = [row(), row()]
        expectEqual(LyricSecondaryLine.translation.showsLyricListSecondary(in: plain), false,
                    "多行歌词: 选译文、这首一句译文都没有时不算带小字")
        expectEqual(LyricSecondaryLine.translation.showsLyricListSecondary(in: plain + [row(translation: "")]), false,
                    "多行歌词: 空译文不算")
        expectEqual(LyricSecondaryLine.translation.showsLyricListSecondary(in: plain + [row(translation: "Story")]), true,
                    "多行歌词: 有一句带译文就按带小字算")
        expectEqual(LyricSecondaryLine.romanization.showsLyricListSecondary(in: plain + [row(translation: "Story")]), false,
                    "多行歌词: 选读音时只看读音")
        expectEqual(LyricSecondaryLine.romanization.showsLyricListSecondary(in: plain + [row(roma: "gu shi")])
                    && LyricSecondaryLine.romanization.showsLyricListSecondary(in: plain + [row(groups: true)]), true,
                    "多行歌词: 整行读音或逐词标注都算带小字")
        expectEqual(LyricSecondaryLine.nextLine.showsLyricListSecondary(in: [row(roma: "a", translation: "b")])
                    || LyricSecondaryLine.off.showsLyricListSecondary(in: [row(roma: "a", translation: "b")]), false,
                    "多行歌词: 副行选「下一句」/ 不显示时列表不带小字")

        let uiDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        func src(_ n: String) -> String { (try? String(contentsOf: uiDir.appendingPathComponent(n), encoding: .utf8)) ?? "" }
        let v = notchCardSource(src), ctrl = src("NotchLyricsWindowController.swift")
        let stage = notchStageSource(src), list = src("NotchExpandedLyricList.swift")
        expectEqual(src("../Settings/AppSettings.swift").contains(
            "max(layout.defaultLineHeight(for: font), ceil(font.ascender - font.descender + font.leading))"), true,
                    "多行歌词同时容纳整句和逐字行框，楷体不丢首行")
        expectEqual(sourceHas(v, "var showsExpandedLyricList: Bool { cardLayout.showsExpandedLyricList }")
                    && sourceHas(v, "var showsExpandedLyricPreview: Bool { cardLayout.showsExpandedLyricPreview }"), true,
                    "多行歌词: 这首有歌词、不在广告时才换成列表,开着时不画下一句预览")
        expectEqual(sourceHas(v, "func cardHeight(expanded: Bool) -> CGFloat { cardLayout.cardHeight(expanded: expanded) }")
                    && sourceHas(v, ".padding(.top, top + headerHeight + controller.expandedLyricCellHeight)"), true,
                    "多行歌词: 卡片高度和展开区落点读同一个判据")
        expectEqual(sourceHas(v, ".modifier(NotchCardLayerActive(active: expanded && !showsList && !controller.adStatusInHeader, staggered: staggered))"), true,
                    "多行歌词: 展开那份歌词行让给列表时藏着停表")
        expectEqual(sourceHas(ctrl, "height: max(geo.notchHeight + max(lyricRowHeight, expandedLyricListHeight) + expandedExtraHeightMax,")
                    && sourceHas(v, "var expandedExtraHeightMax: CGFloat { cardLayout.expandedExtraHeightMax }"), true,
                    "多行歌词: 窗口按列表和歌词行里高的那个留,开着时不留下一句预览那一截")
        expectEqual(sourceHas(stage, "chrome.contentTopInset + max(NotchLyricRowMetrics.rowHeight, chrome.expandedLyricListHeight)")
                    && sourceHas(stage, "settings.notchExpandedLyricList = AppSettings.defaultNotchExpandedLyricList")
                    && sourceHas(stage, "settings.notchExpandedLyricListLines = AppSettings.defaultNotchExpandedLyricListLines"), true,
                    "多行歌词: 编辑台舞台按列表留高度,两项进「恢复默认」")
        expectEqual(sourceHas(stage, "var lyricHeight = chrome.isExpanded ? chrome.expandedLyricCellHeight : chrome.lyricRowHeight"),
                    true, "多行歌词: 编辑台预览卡上「歌词行」那块可点区域框整段列表,「展开态」那块从列表下面开始")
        expectEqual(sourceHas(list, "interactive: false,\n minimumEdgePadding: 0,\n placement: placement(height: proxy.size.height),")
                    && sourceHas(src("LyricsLayerList.swift"), "var y = max(minimumEdgePadding, viewport * 0.395)"), true,
                    "多行歌词: 列表留白不套歌词窗口那条 88pt 下限,没有当前句时第一句不掉到视口下沿")
        let layerList = src("LyricsLayerList.swift")
        expectEqual(list.contains("previewMetrics: feed.textMetrics")
                    && layerList.contains("s.currentGapIndex == nil && i == s.currentLineIndex")
                    && layerList.contains("i == focus ? rowLayouts[i].full : rowLayouts[i].compact")
                    && src("LyricsLayerListRow.swift").contains("var previewMetrics: NotchTextMetrics? = nil"), true,
                    "仅灵动岛当前句放大，其他窗口沿用等高布局")
        expectEqual(sourceHas(list, "introAnchor: p.activeAnchor, anchorsIntroWithoutMarker: true,\n gapRowHeight: p.gapRowHeight, hidesCutLines: true)")
                    && sourceHas(layerList, "let gapHeight = placement.gapHeight(fontSize: fontSize)")
                    && sourceHas(layerList, "return aligned(gapY, placement.gapHeight(fontSize: s.style.fontSize), placement.activeAnchor)")
                    && sourceHas(layerList, "y: gapY + (placement.gapHeight(fontSize: s.style.fontSize) - dot) / 2")
                    && sourceHas(layerList, "if !rowY.isEmpty, s.gapMarkers[-1] != nil || placement.anchorsIntroWithoutMarker {\n return aligned(rowY[0], rowHeights[0], placement.introAnchor)"),
                    true, "多行歌词: 「•••」那一排的高度、开场锚位由灵动岛的摆法给,排版、滚动、点的位置读同一份")
        expectEqual(sourceHas(layerList, "static let window = LyricsLayerListPlacement(activeAnchor: 0.37, topClear: 0.075, topOpaque: 0.2,\n bottomOpaque: 0.9, bottomClear: 1)")
                    && sourceHas(layerList, "var introAnchor: CGFloat = 0.52")
                    && sourceHas(layerList, "func gapHeight(fontSize: CGFloat) -> CGFloat { gapRowHeight ?? fontSize * 0.5 }"), true,
                    "多行歌词: 歌词窗口的「•••」仍是半个字号、开场仍锚 52%")
        expectEqual(sourceHas(list, "NotchExpandedMetrics.lyricListPlacement(height: height, secondaryRow: feed.showsSecondaryRow, text: feed.textMetrics)")
                    && sourceHas(list, "secondary.showsLyricListSecondary(in: MiniLyricsSelection.lines(all, karaoke: karaoke).lazy.map(\\.line))")
                    && !list.contains("feed.secondaryLine.showsLyricListSecondary"), true,
                    "多行歌词: 摆法按这首歌实际有没有小字算行距,不按设置里的副行")
        expectEqual(sourceHas(v, "if showsList {\n NotchExpandedLyricList(tint: lyricListTint, bannerTint: accentOrWhite, gate: controller.feedGate,\nsettings: controller.lookSettingsChanges)\n .frame("), true,
                    "多行歌词: 列表自己接横幅,展开且显示列表时横幅照样看得见")
        let layerActiveBody = sourceBody("struct NotchCardLayerActive: ViewModifier", in: src("NotchCardModifiers.swift"))
        expectEqual(sourceHas(layerActiveBody, ".allowsHitTesting(active)")
                    && sourceHas(layerActiveBody, ".accessibilityHidden(!active)"), true,
                    "灵动岛卡片: 藏着的那一块不吃点击、对读屏隐藏(NotchCardLayerActive)")
        expectEqual(sourceHas(list, "suspendsBlur: true,")
                    && sourceHas(list, "surfaceVisible: layerActive,"), true,
                    "多行歌词: 不做景深模糊、所在那一层看不见时停表")
        expectEqual(sourceHas(list, "guard PlaybackCoordinator.shared.acceptsSeek, lines.indices.contains(index) else { return }")
                    && sourceHas(list, "PlaybackCoordinator.shared.seek(toLyricsMs: lines[index].timeMs)")
                    && sourceHas(list, "if PlaybackCoordinator.shared.acceptsSeek || feed.credit != nil {\n Color.clear\n .contentShape(Rectangle())"), true,
                    "多行歌词: 点一句跳过去(减回歌词偏移),播放器不能挪进度时只看不点")
        expectEqual(sourceHas(list, "case .active(let point): listHandle.view?.hoverLine(at: point)")
                    && sourceHas(list, "guard let index = listHandle.view?.lineIndex(at: value.location) else { return }"), true,
                    "多行歌词: 悬停和点按由 SwiftUI 接住,再按位置问列表是哪一行(同层 AppKit 视图收不到鼠标)")
        expectEqual(sourceHas(list, ".onDisappear { listHandle.view?.hoverLine(at: nil) }")
                    && sourceHas(list, ".accessibilityHidden(true)"), true,
                    "多行歌词: 接鼠标那一层撤掉时放掉点亮的那句,对读屏隐藏")
        expectEqual(sourceHas(src("LyricsLayerList.swift"), "override func hitTest(_ point: NSPoint) -> NSView? { interactive ? super.hitTest(point) : nil }"),
                    true, "多行歌词: 列表自己不接鼠标,滚轮落到灵动岛的手势上")
    }

    // ---- 锁屏时显示(05 章决策 122) ----
    do {
        var watch = LockScreenUnlockWatch()
        expectEqual(watch.observe(sessionLocked: false), false, "锁屏显示: 还没见到会话锁着时读到没锁不算解锁(锁屏通知可能先到)")
        expectEqual(watch.observe(sessionLocked: true), false, "锁屏显示: 锁着时不解锁")
        expectEqual(watch.observe(sessionLocked: true), false, "锁屏显示: 一直锁着时不解锁")
        expectEqual(watch.observe(sessionLocked: false), true, "锁屏显示: 见过锁着之后读到没锁就算解锁")

        let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        func src(_ name: String) -> String {
            (try? String(contentsOf: ui.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        let controller = src("NotchLyricsWindowController.swift")
        let presenter = src("NotchLockScreenPresenter.swift")
        let space = src("LockScreenSpace.swift")
        let appDelegate = src("../AppDelegate.swift")
        let initBody = controller.components(separatedBy: "convenience init(pinnedScreenID: String?, presentsOnLockScreen: Bool = false) {").last ?? ""
        let hiddenAt = initBody.range(of: "isVisible = false")?.lowerBound
        let playingAt = initBody.range(of: "PlaybackCoordinator.shared.$isPlayingSmoothed.sink")?.lowerBound
        expectEqual(hiddenAt != nil && playingAt != nil && hiddenAt! < playingAt!
                        && initBody.contains("if presentsOnLockScreen {")
                        && sourceHas(initBody, "isVisible = false\n panel.ignoresMouseEvents = true\n }"), true,
                    "锁屏显示: 锁屏那份先藏着(挪进锁屏那层之前不露面)、不接鼠标")
        let adoptBody = sourceBody("private static func instance(for screenID: String) -> NotchLyricsWindowController? {", in: presenter)
        let debugBody = sourceBody("private static func debugInstance(for screenID: String) -> NotchLyricsWindowController? {", in: presenter)
        let dropBody = sourceBody("private static func dropDebugInstance() {", in: presenter)
        func teardowns(_ text: String) -> Int { text.components(separatedBy: ".teardown()").count - 1 }
        expectEqual(sourceHas(adoptBody, "let instance = NotchLyricsWindowController(pinnedScreenID: screenID, presentsOnLockScreen: true)\n guard let window = instance.window, LockScreenSpace.adopt(window) else {")
                        && teardowns(adoptBody) == 1
                        && teardowns(presenter) == teardowns(adoptBody) + teardowns(debugBody) + teardowns(dropBody)
                        && !presenter.contains("instances[screenID]?.teardown()")
                        && sourceHas(adoptBody, "instances[screenID] = instance"), true,
                    "锁屏显示: 挪进锁屏那层的窗口留着不销毁,只有没挪进去的才拆(另外只拆模拟用的那份)")
        expectEqual(!debugBody.contains("LockScreenSpace.adopt") && !debugBody.contains("instances[")
                        && sourceHas(debugBody, "WindowActivation.hideOwned(window)\n debugInstance = (screenID, instance)")
                        && sourceHas(presenter, "let instance = debugLocked != nil ? debugInstance(for: wanted) : instance(for: wanted)")
                        && sourceHas(sourceBody("static func setDebug(", in: presenter), "if debugLocked == nil { dropDebugInstance() }")
                        && sourceHas(dropBody, "WindowActivation.releaseOwned(window)"), true,
                    "锁屏显示: debug/notch-lock-screen 露的那份不挪进锁屏那层(没锁时那层盖在最上面)、上屏前压到墙纸后面,交还时拆掉")
        expectEqual(sourceHas(presenter, "shownInstance(shownScreenID)?.syncStateFromSettings(notchEnabled: false)")
                        && sourceHas(sourceBody("private static func shownInstance(", in: presenter),
                                     "debugLocked != nil ? debugInstance?.controller : instances[screenID]")
                        && sourceHas(presenter, "instance.syncStateFromSettings(notchEnabled: true)")
                        && !presenter.contains("NotchLyricsWindowController.shared"), true,
                    "锁屏显示: 显隐经 syncStateFromSettings 定,不碰灵动岛 .shared")
        expectEqual(sourceHas(sourceBody("func syncStateFromSettings(notchEnabled: Bool? = nil) {", in: controller),
                              "recomputeGeometry(animate: false)\n updateActualVisibility(isPlayingNow: PlaybackCoordinator.shared.isPlayingSmoothed)\n refreshFullScreenCover()"), true,
                    "锁屏显示: 先按这块屏现在的几何摆好再上屏,锁屏那份不收屏幕参数变化,反过来会先在旧位置露一下(05 章决策 185)")
        expectEqual(sourceHas(presenter, "settings.$notchShowOnLockScreen\n .combineLatest(settings.$notchOverlayEnabled)\n .dropFirst()\n .sink { enabled, notchEnabled in apply(enabled: enabled && notchEnabled) }"), true,
                    "锁屏显示: 开关和灵动岛总开关从 sink 参数拿")
        expectEqual(space.contains("dlopen(\"/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight\", RTLD_LAZY)")
                        && space.contains("guard let functions = Self.functions, window.windowNumber > 0 else { return false }"), true,
                    "锁屏显示: SkyLight 函数运行时查找,查不到不显示")
        expectEqual(space.contains("private typealias ShowSpaces = @convention(c) (Int32, CFArray) -> Void")
                        && space.contains("private typealias SpaceAddWindowsAndRemoveFromSpaces = @convention(c) (Int32, Int32, CFArray, Int32) -> Void")
                        && !space.contains("[window.windowNumber] as CFArray, 7) =="), true,
                    "锁屏显示: 显示 Space、挪窗口两个函数没有返回值,不拿残留值判成败")
        expectEqual(sourceHas(appDelegate, "NotchLockScreenPresenter.setLocked(screenIsLocked && !sessionIsInactive)\n")
                        && sourceHas(appDelegate, "let lockScreenShowsLyrics = NotchLockScreenPresenter.isPresenting && !screensAreAsleep\n LocalPlaybackSource.shared.setScreenLocked(hidden && !lockScreenShowsLyrics)")
                        && appDelegate.contains("NotchLockScreenPresenter.start()"), true,
                    "锁屏显示: 先定锁屏那份露不露,再按它决定歌词那一拍停不停")
        let poll = sourceBody("private static func syncUnlockPoll() {", in: presenter)
        let pollSession = sourceBody("private static func pollSession() {", in: presenter)
        expectEqual(!presenter.contains("CGSessionCopyCurrentDictionary")
                        && sourceHas(presenter, "private static let sessionReads = SingleFlightBackgroundRead<Bool>()")
                        && sourceHas(poll, "Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in\n MainActor.assumeIsolated { pollSession() }\n }")
                        && sourceHas(pollSession, "sessionReads.start(priority: .userInitiated, read: { MainThreadThrottle.screenIsLocked() }) { sessionLocked in")
                        && sourceHas(pollSession, "guard unlockPoll != nil, unlockWatch.observe(sessionLocked: debugSession ?? sessionLocked) else { return }\n log.notice(\"session unlocked before the unlock notification\")\n if debugLocked != nil { setDebug(state: .unlocked, session: nil) } else { setLocked(false) }"), true,
                    "锁屏显示: 解锁兜底轮询照旧 0.5 秒一拍,会话锁没锁在后台问(单飞:上一拍没回来不叠),回主线程交给 unlockWatch")
        expectEqual(sourceHas(poll, "unlockPoll?.invalidate()\n unlockPoll = nil\n sessionReads.invalidate()\n return"), true,
                    "锁屏显示: 轮询停下时作废还在飞的那次,旧的一拍回来不会在下一轮锁屏里误判解锁")
    }

    // ---- 歌词颜色「自定义」(05 章决策 153):只管歌词字,默认仍跟强调色;自定义也管展开时的多行歌词列表,彩虹不管 ----
    do {
        expectEqual(NotchLyricsColor.allCases.map(\.rawValue), ["accent", "custom", "rainbow"], "歌词颜色: 三档,顺序同设置页")
        expectEqual(NotchLyricsColor.resolved(stored: "custom", fallback: .accent).rawValue, "custom", "歌词颜色: 存过自定义就是自定义")
        expectEqual(NotchLyricsColor.resolved(stored: nil, fallback: .accent), .accent, "歌词颜色: 没存过仍是跟随强调色")
        func rgb(_ hex: String) -> [Int] {
            let c = NotchLyricsColor.customRGB(hex: hex)
            return [c.r, c.g, c.b].map { Int(($0 * 255).rounded()) }
        }
        expectEqual(rgb("#FF8000FF"), [255, 128, 0], "歌词颜色: 取色器存的 #RRGGBBAA 取 RGB")
        expectEqual(rgb("#FF800040"), [255, 128, 0], "歌词颜色: 存着的不透明度不用,字恒不透明")
        expectEqual(rgb("3366CC"), [51, 102, 204], "歌词颜色: 不带井号、不带不透明度也认")
        expectEqual([rgb(""), rgb("#XYZ")], [[255, 255, 255], [255, 255, 255]], "歌词颜色: 没选过或认不出时是白色")
        func luma(_ c: (r: Double, g: Double, b: Double)) -> Double { 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b }
        let orange = NotchLyricsColor.customRGB(hex: "#FF8000FF")
        let orangeUnsung = NotchLyricsColor.customUnsungRGB(hex: "#FF8000FF", opacity: 0.35)
        expectEqual(luma(orangeUnsung) >= 0.35 - 0.001 && luma(orangeUnsung) > luma((orange.r * 0.35, orange.g * 0.35, orange.b * 0.35)),
                    true, "歌词颜色: 自定义色未唱的部分不暗于白字打同一个折,比直接打折亮")
        expectEqual(luma(orangeUnsung) < luma(orange) && orangeUnsung.r > orangeUnsung.g && orangeUnsung.g > orangeUnsung.b, true,
                    "歌词颜色: 未唱仍比已唱暗,色相族不变")
        let whiteUnsung = NotchLyricsColor.customUnsungRGB(hex: "", opacity: 0.35)
        expectEqual([whiteUnsung.r, whiteUnsung.g, whiteUnsung.b].allSatisfy { abs($0 - 0.35) < 0.001 }, true,
                    "歌词颜色: 白色未唱就是同一个折的灰,跟强调色档白字时一样")
        expectEqual(NotchLyricsColor.allCases.filter(\.tintsExpandedLyricList).map(\.rawValue), ["custom"],
                    "歌词颜色: 展开时的多行歌词列表只跟自定义,彩虹、强调色两档照旧跟强调色")

        let appDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func app(_ n: String) -> String {
            (try? String(contentsOf: appDir.appendingPathComponent(n), encoding: .utf8)) ?? ""
        }
        let settings = app("Settings/AppSettings.swift")
        expectEqual(sourceHas(settings, "static let notchLyricsColorHex = \"np:notchLyricsColorHex\"")
                        && sourceHas(settings, "static let defaultNotchLyricsColorHex = \"\"")
                        && sourceHas(settings, "didSet { defaults.set(notchLyricsColorHex, forKey: Keys.notchLyricsColorHex) }")
                        && sourceHas(settings, "notchLyricsColorHex = defaults.string(forKey: Keys.notchLyricsColorHex) ?? Self.defaultNotchLyricsColorHex"),
                    true, "歌词颜色: 自定义色单存一个键,没存过是空串(= 白)")
        let reset = app("UI/NotchSettingsRows.swift")
        expectEqual(sourceHas(reset, "settings.notchLyricsColorHex = AppSettings.defaultNotchLyricsColorHex"), true,
                    "歌词颜色: 「重置」连自定义色一起恢复")
        let playback = app("UI/NotchPlayback.swift")
        expectEqual(sourceHas(playback, "s.$notchLyricsColorHex.removeDuplicates()"), true,
                    "歌词颜色: 自定义色走 NotchPlayback 现读")
        let view = app("UI/NotchLyricsView.swift")
        expectEqual(sourceHas(app("UI/NotchLyricsView+LyricRow.swift"),
                              "playback.lyricsColor == .custom ? playback.lyricsCustomUnsungColor\n: fg.withAlphaComponent(")
                        && sourceHas(app("UI/NotchLyricsView+LyricRow.swift"), "baseColor: karaokeUnsungColor(fg),")
                        && sourceHas(playback, "lyricsCustomUnsungColor = NSColor(srgbRed: u.r, green: u.g, blue: u.b, alpha: 1)")
                        && sourceHas(playback, "NotchLyricsColor.customUnsungRGB(hex: hex, opacity: WordKaraokeGradient.dimOpacity)"), true,
                    "歌词颜色: 自定义时逐字行未唱部分用提亮后的不透明色")
        expectEqual(sourceHas(view, "case .custom: return playback.lyricsCustomColor")
                        && sourceHas(view, "case .rainbow: return .white")
                        && sourceHas(view, "case .accent: return accentOrWhite")
                        && sourceHas(view, "NotchExpandedLyricList(tint: lyricListTint, bannerTint: accentOrWhite, gate: controller.feedGate,\nsettings: controller.lookSettingsChanges)")
                        && sourceHas(view, "playback.lyricsColor.tintsExpandedLyricList ? lyricInk : accentOrWhite"), true,
                    "歌词颜色: 歌词字按三档取色,多行列表只在自定义时跟歌词字")
        let row = sourceBody("private struct NotchLyricsColorRow: View", in: app("SettingsView.swift"))
        expectEqual(sourceHas(row, "if settings.notchLyricsColor == .custom {\nAppColorPicker(")
                        && sourceHas(row, "set: { settings.notchLyricsColorHex = $0.hexStringWithAlpha }")
                        && sourceHas(row, "supportsOpacity: false"), true,
                    "歌词颜色: 选了自定义才露取色器,不给不透明度")
        expectEqual(sourceHas(app("UI/NotchEditorStage.swift"), "settings.notchLyricsColor == .custom ? L10n.t(\"自定义颜色\")"), true,
                    "歌词颜色: 工具栏摘要选了自定义报「自定义颜色」")
    }

    // ---- 展开态审查(05 章决策 186):进度条的分母和占位、快捷操作格号、播放控制被拦下、连着报喜 ----
    do {
        let fetched = Date(timeIntervalSince1970: 1_790_300_000)
        let catalog = ProgressAnchor(durationMs: 435_364, progressMs: 430_000, rate: 1, progressTs: nil, baseAgeMs: 0, fetchedAt: fetched)
        expectEqual(ProgressAnchor.shownDurationMs(anchor: catalog, playingDurationMs: 430_853), 430_853,
                    "进度分母: 有在放那一版的时长就用它(空间音频版比目录短 4.5 秒)")
        expectEqual(ProgressAnchor.shownDurationMs(anchor: catalog, playingDurationMs: nil), 435_364, "进度分母: 没有才用锚点自带的")
        expectEqual(ProgressAnchor.shownDurationMs(anchor: catalog, playingDurationMs: 0), 435_364, "进度分母: 0 当没有")
        expectEqual(ProgressAnchor.shownDurationMs(anchor: nil, playingDurationMs: 200_000), 200_000, "进度分母: 没锚点看在放那一版的")
        expectEqual([ProgressAnchor.shownDurationMs(anchor: catalog, playingDurationMs: 435_364 - 15_000),
                     ProgressAnchor.shownDurationMs(anchor: catalog, playingDurationMs: 435_364 - 15_001),
                     ProgressAnchor.shownDurationMs(anchor: catalog, playingDurationMs: 200_000)],
                    [420_364, 435_364, 435_364],
                    "进度分母: 差出空间音频那个区间(15 秒)就不是同一份录音(换歌那一拍两样先后到),用锚点自带的、跟位置配套")
        expectEqual(ProgressAnchor.shownDurationMs(anchor: nil, playingDurationMs: nil), nil, "进度分母: 两样都没有是 nil")
        expectEqual(catalog.shownPositionMs(now: fetched.addingTimeInterval(3), playingDurationMs: 430_853), 430_853,
                    "进度位置: 外推越过在放那一版的结尾时夹在结尾(剩余显示 0:00,不是 -0:04)")
        expectEqual(catalog.shownPositionMs(now: fetched.addingTimeInterval(0.5), playingDurationMs: 430_853), 430_500,
                    "进度位置: 没越过就是外推值")
        expectEqual(catalog.shownPositionMs(now: fetched.addingTimeInterval(9), playingDurationMs: nil), 435_364,
                    "进度位置: 没有在放那一版的时长时照旧夹在锚点时长")
        let shortCatalog = ProgressAnchor(durationMs: 420_000, progressMs: 419_000, rate: 1, progressTs: nil, baseAgeMs: 0, fetchedAt: fetched)
        expectEqual([shortCatalog.shownPositionMs(now: fetched.addingTimeInterval(5), playingDurationMs: 430_853),
                     shortCatalog.shownPositionMs(now: fetched.addingTimeInterval(20), playingDurationMs: 430_853)],
                    [424_000, 430_853],
                    "进度位置: 在放那一版比锚点时长长时照外推走过锚点时长,只夹在在放那一版的结尾")

        let uiDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        func src(_ n: String) -> String { (try? String(contentsOf: uiDir.appendingPathComponent(n), encoding: .utf8)) ?? "" }
        let scrubber = sourceBody("var body: some View", in: src("NotchScrubber.swift"))
        expectEqual(sourceHas(scrubber, "if let anchor, let total = ProgressAnchor.shownDurationMs(anchor: anchor, playingDurationMs: playingDurationMs) {")
                    && sourceHas(scrubber, "?? anchor.shownPositionMs(now: now, playingDurationMs: playingDurationMs)")
                    && !scrubber.contains("anchor.durationMs") && !scrubber.contains("extrapolatedPositionMs"), true,
                    "展开进度条: 播放中的分母、剩余时间、拖动换算用在放那一版的时长,跟暂停那一支同一个数")
        expectEqual(sourceHas(scrubber, "} else if reservesHeight {")
                    && sourceHas(scrubber, "scrubberAndTimes(durationMs: 1, ticking: false) { _ in 0 }\n.hidden()\n.accessibilityHidden(true)"), true,
                    "展开进度条: 留了高度、锚点和冻结位置都没到时画同高的隐形占位,播放键不挪")
        expectEqual(sourceHas(src("NotchLyricsView+Expanded.swift"), "reservesHeight: controller.expandedShowsScrubber,")
                    && sourceHas(src("NotchLyricsView+Expanded.swift"), "hasScrubber: controller.expandedShowsScrubber,"), true,
                    "展开进度条: 占不占位跟展开区留不留这一段高度读同一个判据")

        // 快捷操作格号:左边起头那颗时有时无,其余各格的格号不变。
        let slots = NotchQuickSlots(rows: [[.close, .settings, nil, .favorite, .copyLine]])
        let withCopy = slots.visibleCells(0, visibleSlots: 10, available: { _ in true })
        let withoutCopy = slots.visibleCells(0, visibleSlots: 10, available: { $0 != .copyLine })
        expectEqual(withCopy.map(\.slot), [4, 3, 2, 1, 0], "快捷操作格号: 从左往右,格号是从右数的")
        expectEqual(withoutCopy.map(\.slot), [3, 2, 1, 0], "快捷操作格号: 最左那颗画不出时整排不画它,别的格号不变")
        expectEqual(Dictionary(uniqueKeysWithValues: withoutCopy.compactMap { c in c.action.map { (c.slot, $0) } }),
                    Dictionary(uniqueKeysWithValues: withCopy.compactMap { c in c.action.map { (c.slot, $0) } }.filter { $0.1 != .copyLine }),
                    "快捷操作格号: 同一格号始终是同一颗键")
        expectEqual(slots.visibleRow(0, visibleSlots: 10, available: { _ in true }), withCopy.map(\.action),
                    "快捷操作格号: visibleRow 是 visibleCells 去掉格号")

        // 连着报喜:按这一条认身份,一条直接换成另一条时扫光重来。
        let card = src("NotchLyricsView.swift")
        expectEqual(sourceHas(card, "NotchMilestonePanel(milestone: milestone, tint: accentOrWhite, animated: !reduceMotion)\n.id(milestone)"), true,
                    "报喜面板: 按里程碑认身份,直接换成另一条时 shine 从头扫")
        let a = ListenMilestone(kind: .track, count: 100, title: "a", artist: "x")
        expectEqual(Set([a, a, ListenMilestone(kind: .total, count: 100, title: "a", artist: "x")]).count, 2,
                    "报喜面板: 种类、次数、歌名、歌手一样才是同一条")
    }

    // ---- 界面上的总时长统一用在放那一版的(05 章决策 186):别处不再拿锚点的目录时长优先 ----
    do {
        let appDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        var hits: [String] = []
        if let files = FileManager.default.enumerator(at: appDir, includingPropertiesForKeys: nil) {
            for case let url as URL in files where url.pathExtension == "swift" {
                guard let text = try? String(contentsOf: url, encoding: .utf8),
                      sourceBytes(text, contain: "durationMs") else { continue }
                for pattern in ["anchor?.durationMs ?? ", "[anchor?.durationMs,", "anchor?.durationMs).flatMap"]
                where sourceBytes(text, contain: pattern) {
                    hits.append("\(url.lastPathComponent): \(pattern)")
                }
            }
        }
        expectEqual(hits.sorted(), [],
                    "总时长: 进度条、剩余时间、拖动换算、Discord、菜单栏图标都走 ProgressAnchor.shownDurationMs")
    }

    // ---- 灵动岛窗口改帧先夹在屏幕内(崩溃 C12) ----
    //
    // 27.2.1 上 SwiftUI 宿主的窗口尺寸桥把灵动岛窗口宽度一趟趟放大到 20 多亿,撞上 AppKit 帧范围断言中止。
    // 行为:超大、无穷、NaN、负值、0 都夹回屏幕内或拿当前帧顶上;正常值一个字不改、不算被夹。
    // 契约:灵动岛窗口三个改帧入口都走 WindowFrameClamp,被夹时记诊断。
    do {
        print("\n== 灵动岛窗口改帧夹在屏幕内(崩溃 C12) ==")
        let main = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let side = CGRect(x: 1512, y: 0, width: 2560, height: 1440)
        let screens = [main, side]
        let current = CGRect(x: 1426, y: 688, width: 660, height: 294)
        let normal = CGRect(x: 426, y: 688, width: 660, height: 294)
        expectEqual(WindowFrameClamp.clamp(normal, current: current, screens: screens),
                    WindowFrameClamp.Result(frame: normal, clamped: false), "帧夹取: 正常值原样放行、不算被夹")
        let edge = CGRect(x: 0, y: 0, width: 1512, height: 982)
        expectEqual(WindowFrameClamp.clamp(edge, current: current, screens: screens).clamped, false,
                    "帧夹取: 正好等于屏幕尺寸不算越界")
        // 崩溃现场那一帧:原点不变,宽度 1.5·w − h 滚到 30 亿。
        let runaway = CGRect(x: 1426, y: 1146, width: 3_095_069_649, height: 294)
        expectEqual(WindowFrameClamp.clamp(runaway, current: CGRect(x: 1426, y: 1146, width: 2_063_379_962, height: 294),
                                           screens: [CGRect(x: 0, y: 0, width: 3008, height: 1440)]),
                    WindowFrameClamp.Result(frame: CGRect(x: 1426, y: 1146, width: 3008, height: 294), clamped: true),
                    "帧夹取: 崩溃现场的超大宽度夹到所在屏幕宽,原点、高度不动")
        expectEqual(WindowFrameClamp.clamp(CGRect(x: 1600, y: 0, width: 9000, height: 5000), current: current, screens: screens).frame,
                    CGRect(x: 1600, y: 0, width: 2560, height: 1440), "帧夹取: 上限按目标原点所在的那块屏")
        expectEqual(WindowFrameClamp.clamp(CGRect(x: 426, y: 688, width: CGFloat.infinity, height: 294), current: current, screens: screens).frame,
                    CGRect(x: 426, y: 688, width: 660, height: 294), "帧夹取: 宽度无穷拿当前宽顶上")
        expectEqual(WindowFrameClamp.clamp(CGRect(x: 426, y: 688, width: 660, height: CGFloat.nan), current: current, screens: screens).frame,
                    CGRect(x: 426, y: 688, width: 660, height: 294), "帧夹取: 高度 NaN 拿当前高顶上")
        expectEqual(WindowFrameClamp.clamp(CGRect(x: 426, y: 688, width: -20, height: -1), current: current, screens: screens).frame,
                    CGRect(x: 426, y: 688, width: 660, height: 294), "帧夹取: 负宽、负高拿当前帧顶上")
        expectEqual(WindowFrameClamp.clamp(CGRect(x: 426, y: 688, width: 0, height: 0), current: current, screens: screens).clamped, false,
                    "帧夹取: 零尺寸照常放行(面板先按 .zero 建再摆位)")
        expectEqual(WindowFrameClamp.clamp(CGRect(x: CGFloat.nan, y: -CGFloat.infinity, width: 660, height: 294), current: current, screens: screens).frame,
                    CGRect(x: 1426, y: 688, width: 660, height: 294), "帧夹取: 原点非有限拿当前原点顶上")
        expectEqual(WindowFrameClamp.clamp(CGRect(x: 0, y: 0, width: CGFloat.infinity, height: CGFloat.nan),
                                           current: CGRect(x: CGFloat.nan, y: 0, width: CGFloat.infinity, height: -1), screens: screens).frame,
                    CGRect(x: 0, y: 0, width: 1512, height: 982), "帧夹取: 要设的和当前的都坏,落到所在屏幕尺寸")
        expectEqual(WindowFrameClamp.clamp(CGRect(x: 99_999, y: 0, width: 99_999, height: 300), current: current, screens: screens).frame,
                    CGRect(x: 99_999, y: 0, width: 2560, height: 300), "帧夹取: 原点不在任何屏上,按各屏最大宽高夹")
        expectEqual(WindowFrameClamp.clamp(CGRect(x: 0, y: 0, width: 1e12, height: 1e12), current: .zero, screens: []).frame.size,
                    WindowFrameClamp.fallbackLimit, "帧夹取: 一块屏都没有时按兜底上限")
        let sized = WindowFrameClamp.clamp(size: CGSize(width: 1e10, height: 294), current: current, screens: screens)
        expectEqual([sized.size.width, sized.size.height], [1512, 294], "帧夹取: setContentSize 那一路按当前原点所在屏夹")
        expectEqual(sized.clamped, true, "帧夹取: setContentSize 被夹时报出来")
        expectEqual(WindowFrameClamp.clamp(size: CGSize(width: 660, height: 294), current: current, screens: screens).clamped, false,
                    "帧夹取: setContentSize 正常值不算被夹")

        let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        func uiText(_ name: String) -> String { (try? String(contentsOf: ui.appendingPathComponent(name), encoding: .utf8)) ?? "" }
        let window = uiText("NotchLyricsWindow.swift"), clampedPanel = uiText("ScreenClampedPanel.swift")
        expectEqual(sourceHas(sourceBody("override func setFrame(_ frameRect: NSRect, display flag: Bool)", in: clampedPanel),
                              "super.setFrame(guardedFrame(frameRect, via: \"setFrame\"), display: flag)")
                    && sourceHas(sourceBody("override func setFrame(_ frameRect: NSRect, display displayFlag: Bool, animate animateFlag: Bool)", in: clampedPanel),
                                 "super.setFrame(guardedFrame(frameRect, via: \"setFrameAnimate\"), display: displayFlag, animate: animateFlag)")
                    && sourceHas(sourceBody("override func setContentSize(_ size: NSSize)", in: clampedPanel),
                                 "WindowFrameClamp.clamp(size: size, current: frame, screens: NSScreen.screens.map(\\.frame))")
                    && sourceHas(sourceBody("override func setContentSize(_ size: NSSize)", in: clampedPanel), "super.setContentSize(guarded.size)"), true,
                    "帧夹取(契约): 三个改帧入口都先夹再交给 super")
        expectEqual(sourceHas(sourceBody("private func guardedFrame(_ frameRect: NSRect, via entry: String) -> NSRect", in: clampedPanel),
                              "WindowFrameClamp.clamp(frameRect, current: frame, screens: NSScreen.screens.map(\\.frame))")
                    && sourceHas(sourceBody("private func guardedFrame(_ frameRect: NSRect, via entry: String) -> NSRect", in: clampedPanel),
                                 "if result.clamped { noteClamp(via: entry, requested: frameRect) }"), true,
                    "帧夹取(契约): 被夹住时记一条诊断")
        expectEqual([sourceHas(window, "final class NotchLyricsWindow: ScreenClampedPanel {"),
                     sourceHas(uiText("NotchEditorialPanel.swift"), "let panel = ScreenClampedPanel(contentRect: frame,"),
                     sourceHas(uiText("NotchSoundPanelWindow.swift"), "let panel = ScreenClampedPanel(contentRect: .zero,"),
                     sourceHas(uiText("NotchQuickEdit.swift"), "let panel = ScreenClampedPanel(contentRect: .zero,")],
                    [true, true, true, true], "帧夹取(契约): 灵动岛窗口和编辑面板、声音面板、快捷「+」面板都走夹取入口")

        // 根因:SwiftUI App 生命周期下宿主做 contentView 就装窗口尺寸桥,跟 sizingOptions 无关;做子视图不装。
        let controller = (try? String(contentsOf: ui.appendingPathComponent("NotchLyricsWindowController.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(controller, "let container = NotchHostContainerView(frame: NSRect(origin: .zero, size: panel.frame.size)) "
                                          + "container.addSubview(hosting) panel.contentView = container hostingView = hosting")
                    && !sourceHas(controller, "panel.contentView = hosting")
                    && !sourceHas(controller, "replacement.contentView = hostingView"), true,
                    "宿主不做 contentView(契约): 灵动岛窗口的 contentView 是容器,宿主是它的子视图(SwiftUI 不装窗口尺寸桥)")
        expectEqual(sourceHas(sourceBody("final class NotchHostContainerView: NSView", in: window), "return hit === self ? nil : hit"), true,
                    "宿主不做 contentView(契约): 点中容器自己时返回 nil,命中结果跟宿主直接做 contentView 时一样")
    }
}
