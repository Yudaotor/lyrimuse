import Foundation
import CoreGraphics
import LyrimuseCore

// 灵动岛展开卡快捷操作的就地编辑(05 章决策 197):格子模型上的移除 / 添加 / 移动和边界、手势判定、指针离开后的退出、
// 深链和真手势走同一个入口、编辑期间卡片不收起、新文案各语言齐全。

private typealias E = NotchQuickEdit
private typealias S = NotchQuickSlots
private typealias I = NotchQuickIdle

func runNotchQuickEditTests() {
    checkQuickEditHint()
    checkQuickEditNames()
    checkHoverNames()
    let all: (NotchQuickAction) -> Bool = { _ in true }

    // ---- 编辑时画什么 ----
    do {
        let slots = S(rows: [[.close, nil, .settings, .favorite]])
        expectEqual(slots.editCells(0, visibleSlots: 5).map(\.slot), [4, 3, 2, 1, 0], "编辑格子: 看得见的格子全画,从左往右")
        expectEqual(slots.editCells(0, visibleSlots: 5).map(\.action), [nil, .favorite, .settings, nil, .close],
                    "编辑格子: 左边起头的空格、中间的空格都画")
        expectEqual(slots.editCells(1, visibleSlots: 3).map(\.action), [nil, nil, nil], "编辑格子: 第二行空着也画出空格")
        expectEqual(slots.editCells(0, visibleSlots: 2).map(\.slot), [1, 0], "编辑格子: 看不见的灰格不画")
        expectEqual(slots.editCells(0, visibleSlots: 99).count, S.slotsPerRow, "编辑格子: 最多画一行存的格数")
        expectEqual(slots.editCells(2, visibleSlots: 5).count, 0, "编辑格子: 越界的行是空的")
        expectEqual([E.shownRowCount(slots, visibleSlots: 5, editing: true), E.shownRowCount(slots, visibleSlots: 5, editing: false)],
                    [2, 1], "编辑格子: 编辑时头部按两行留高,平时按用了几行")
    }

    // ---- 空闲卡片那排:同一份格子、调灰的键、格子左边另画的两颗(05 章决策 204)----
    do {
        let dimmed: Set<NotchQuickAction> = [.previous, .next, .seekBackward, .seekForward, .shuffle, .repeatMode, .favorite,
                                             .volumeDown, .volumeUp, .mute, .copyLine, .shareLyrics,
                                             .lyricsAdvance, .lyricsDelay, .lyricsOffsetReset, .lastfmLove]
        expectEqual(I.role(.playPause), .resume, "空闲卡片: 播放 / 暂停换成接着放上次那首")
        expectEqual(NotchQuickAction.allCases.filter { I.role($0) == .dimmed }.sorted { $0.rawValue < $1.rawValue },
                    dimmed.sorted { $0.rawValue < $1.rawValue }, "空闲卡片: 只对正在放的那首起作用的键调灰")
        expectEqual(NotchQuickAction.allCases.filter { I.role($0) == .same }.count, NotchQuickAction.allCases.count - dimmed.count - 1,
                    "空闲卡片: 其余键跟放歌时一样")
        for action: NotchQuickAction in [.searchLyrics, .lyricsWindow, .lyricsManager, .toggleLyrics, .menuBarPanel, .openPlayer,
                                         .settings, .close, .divider] {
            expectEqual(I.role(action), .same, "空闲卡片: \(action.rawValue) 没在放歌时照样能用")
        }
        // 开着「快捷操作」用放歌时那份格子,关着用固定那排(从左往右 继续播放 │ 打开菜单栏面板 · 设置 · 关闭)。
        let mine = S(rows: [[.close, .favorite], [.lyricsWindow]])
        expectEqual(I.slots(mine, showsQuickActions: true), mine, "空闲卡片: 开着快捷操作时就是放歌时那份格子,不另存、不改写")
        expectEqual(I.slots(mine, showsQuickActions: false), I.fallback, "空闲卡片: 关着快捷操作时画固定那排")
        expectEqual(I.fallback.visibleRow(0, visibleSlots: 16, available: all), [.playPause, .divider, .menuBarPanel, .settings, .close],
                    "空闲卡片: 固定那排同原来的空闲面板")
        expectEqual(I.leadActions(I.fallback), [], "空闲卡片: 固定那排里两颗都有,左边不另画")
        // 格子里没放的那两颗另画在左边,放了就只画格子里那颗。
        expectEqual(I.leadActions(.default), [.playPause, .menuBarPanel], "空闲卡片: 默认格子里两颗都没有,左边另画两颗")
        expectEqual(I.leadActions(S.default.placing(.playPause, row: 1, slot: 0)), [.menuBarPanel],
                    "空闲卡片: 第二行放了播放 / 暂停也算放了")
        expectEqual(I.leadActions(S(rows: [[.menuBarPanel, .playPause]])), [], "空闲卡片: 两颗都在格子里就不另画")
        expectEqual([I.leadWidth(0), I.leadWidth(1), I.leadWidth(2)], [0, 48, 72], "空闲卡片: 左边每颗一格,外加一格分隔线")
        // 看得见几格同头部的算法(文字列至少 120、封面 32 + 8),再扣左边那几颗。
        let content = 468.0 - 32
        let headerLike = NotchQuickAction.slotsThatFit(capacity: NotchQuickAction.capacity(
            contentWidth: content, showsArtwork: true, showsText: true, artworkSide: 32))
        expectEqual(I.visibleSlots(contentWidth: content, showsLastTrack: true, slots: S(rows: [[.menuBarPanel, .playPause]])),
                    headerLike, "空闲卡片: 左边不另画时看得见的格数同头部开着封面、文字时")
        expectEqual(I.visibleSlots(contentWidth: content, showsLastTrack: true, slots: .default), headerLike - 3,
                    "空闲卡片: 左边另画两颗时少三格(两颗加分隔线)")
        expectEqual(I.visibleSlots(contentWidth: content, showsLastTrack: false, slots: .default) > I.visibleSlots(
                        contentWidth: content, showsLastTrack: true, slots: .default), true,
                    "空闲卡片: 从没放过歌(没有封面)时多出封面那一截")
        expectEqual(I.visibleSlots(contentWidth: 150, showsLastTrack: true, slots: .default), 0,
                    "空闲卡片: 窄到放不下时一格都不画,文字列不让")
        // 放在画不出的格子里(展开卡关了封面多出来的那几格)的照样另画在左边,看得见几格跟着再扣(05 章决策 206)。
        let farLeft = S(rows: [[.menuBarPanel]]).placing(.playPause, row: 0, slot: 15)
        let farLayout = I.layout(contentWidth: content, showsLastTrack: true, slots: farLeft)
        expectEqual(farLayout.lead, [.playPause], "空闲卡片: 播放 / 暂停放在画不出的格子里时左边另画它")
        expectEqual(farLayout.visibleSlots, headerLike - 2, "空闲卡片: 左边另画一颗时少两格(一颗加分隔线)")
        expectEqual(I.visibleSlots(contentWidth: content, showsLastTrack: true, slots: farLeft), farLayout.visibleSlots,
                    "空闲卡片: visibleSlots 跟 layout 同一个数")
        // 左边那颗把格子挤窄,原来刚好看得见的打开菜单栏面板被挤出去,也要另画。
        let edge = S(rows: [[]]).placing(.menuBarPanel, row: 0, slot: headerLike - 1).placing(.playPause, row: 0, slot: 15)
        let edgeLayout = I.layout(contentWidth: content, showsLastTrack: true, slots: edge)
        expectEqual(edgeLayout.lead, [.playPause, .menuBarPanel], "空闲卡片: 被左边那颗挤出看得见那段的键也另画")
        expectEqual(edgeLayout.visibleSlots, headerLike - 3, "空闲卡片: 左边两颗时少三格")
        expectEqual(I.layout(contentWidth: content, showsLastTrack: true, slots: .default).lead, I.leadActions(.default),
                    "空闲卡片: 两颗都没放时同 leadActions")
    }

    // ---- 编辑时平时只画键左边几格空格,拖着时全画 ----
    do {
        let spare = S.editSpareSlots
        expectEqual(spare, 2, "空格: 平时每行在最左那颗键左边多画 2 格")
        let slots = S(rows: [[.close, .settings, .favorite]])
        expectEqual(slots.editShownCount(0, visibleSlots: 15, dragging: false), 3 + spare, "空格: 画到最左那颗键再往左几格")
        expectEqual(slots.editShownCount(0, visibleSlots: 15, dragging: true), 15, "空格: 拖着时看得见的格子全画")
        expectEqual(slots.editShownCount(1, visibleSlots: 15, dragging: false), spare, "空格: 空的第二行画最右几格,好往里放")
        expectEqual(slots.editShownCount(1, visibleSlots: 15, dragging: true), 15, "空格: 拖着时空的第二行也全画")
        let gaps = S(rows: [[.close, nil, nil, .settings], [nil, .favorite]])
        expectEqual(gaps.editShownCount(0, visibleSlots: 15, dragging: false), 4 + spare, "空格: 夹在键之间的空格照画")
        expectEqual(gaps.editShownCount(1, visibleSlots: 15, dragging: false), 2 + spare, "空格: 第二行有键时按它自己最左那颗算")
        expectEqual(slots.editShownCount(0, visibleSlots: 4, dragging: false), 4, "空格: 不超过看得见的格数")
        expectEqual(S(rows: [[nil]]).editShownCount(0, visibleSlots: 1, dragging: false), 1, "空格: 只有一格看得见时画这一格")
        let grey = S(rows: [[nil, nil, nil, nil, nil, .lyricsManager]])
        expectEqual(grey.editShownCount(0, visibleSlots: 4, dragging: false), spare, "空格: 灰格里的键不算,这一行当空行画")
        expectEqual(slots.editShownCount(2, visibleSlots: 15, dragging: true), 0, "空格: 越界的行一格不画")
        expectEqual(slots.editShownCount(0, visibleSlots: 0, dragging: true), 0, "空格: 一格都看不见时不画")
        // 「+」放进的第一个空格总在平时画出来的范围里。
        for layout in [slots, gaps, grey, S(rows: [[.close, .settings, .favorite, .lastfm]]), S(rows: [[]])] {
            for n in [1, 4, 15] {
                guard let first = layout.firstEmpty(visibleSlots: n) else { continue }
                expectEqual(first.slot < layout.editShownCount(first.row, visibleSlots: n, dragging: false), true,
                            "空格: 「+」放进的第一个空格平时就画着(\(layout.stored) 看得见 \(n) 格)")
            }
        }
    }

    // ---- 「+」紧挨画出来的格子,拖着时让到最左 ----
    do {
        let spare = S.editSpareSlots
        let cell = NotchQuickAction.cellWidth, gap = NotchQuickAction.cellSpacing
        let first = S(rows: [[.close, .settings, .favorite]])
        expectEqual(first.editSpan(visibleSlots: 15, dragging: false), 3 + spare, "「+」: 第二行空着时按第一行画到哪算")
        let wider = S(rows: [[.close], [.close, nil, nil, nil, .settings]])
        expectEqual(wider.editSpan(visibleSlots: 15, dragging: false), 5 + spare, "「+」: 第二行画得更多时按第二行算")
        expectEqual(S(rows: [[]]).editSpan(visibleSlots: 15, dragging: false), spare, "「+」: 全空时紧挨最右几格空格")
        expectEqual(first.editSpan(visibleSlots: 4, dragging: false), 4, "「+」: 不超过看得见的格数")
        expectEqual(first.editSpan(visibleSlots: 0, dragging: false), 0, "「+」: 一格都看不见时只剩「+」")
        for layout in [first, wider, S(rows: [[]]), S.default] {
            for n in [1, 4, 9, 15] {
                let all = layout.editSpan(visibleSlots: n, dragging: true)
                expectEqual(all, min(n, S.slotsPerRow), "「+」: 拖着时让到全部看得见格子的最左外侧(\(layout.stored) 看得见 \(n) 格)")
                expectEqual((0..<E.rowCount).allSatisfy { layout.editShownCount($0, visibleSlots: n, dragging: false)
                    <= layout.editSpan(visibleSlots: n, dragging: false) }, true,
                            "「+」: 画出来的格子都在「+」右边(\(layout.stored) 看得见 \(n) 格)")
            }
        }
        // 宽度:「+」一格、间距、再 span 格;落格几何按同一个宽算。
        expectEqual([E.cellsWidth(0), E.cellsWidth(1), E.cellsWidth(3)], [0, cell, 3 * cell + 2 * gap], "「+」: 格子宽连同格间距")
        expectEqual(E.gridWidth(span: 5), cell + gap + E.cellsWidth(5), "「+」: 整块宽 = 「+」、间距、画出来的格子")
        let span = first.editSpan(visibleSlots: 15, dragging: false)
        expectEqual(E.gridWidth(span: 15) - E.gridWidth(span: span), Double(15 - span) * (cell + gap),
                    "「+」: 拖着时整块往左多出没画的那几格,右沿不动")
        expectEqual(E.slot(at: CGPoint(x: E.cellsWidth(6), y: 5), visibleSlots: 6, rowSpacing: 1).map(\.slot), 0,
                    "「+」: 落格几何的右沿就是格子宽")
        expectEqual(E.slot(at: CGPoint(x: E.cellsWidth(6) + 0.5, y: 5), visibleSlots: 6, rowSpacing: 1) == nil, true,
                    "「+」: 过了格子宽就出界")
    }

    // ---- 移除 ----
    do {
        let slots = S(rows: [[.close, .settings, .divider, .favorite]])
        let removed = slots.editClearing(row: 0, slot: 1, visibleSlots: 6)
        expectEqual(removed.stored[0].prefix(4).map { $0 }, ["close", "", "divider", "favorite"], "移除: 这一格变空格,后面的不往里补")
        expectEqual(slots.editClearing(row: 0, slot: 2, visibleSlots: 6).rows[0][2], nil, "移除: 分隔线也能移除")
        expectEqual(slots.editClearing(row: 0, slot: 4, visibleSlots: 6), slots, "移除: 空格移除不变")
        expectEqual(slots.editClearing(row: 0, slot: 3, visibleSlots: 3), slots, "移除: 灰格(看不见)不认")
        let last = S(rows: [[nil, nil, .close]]).editClearing(row: 0, slot: 2, visibleSlots: 6)
        expectEqual(last.placed, [], "移除: 移掉最后一颗,格子全空")
        expectEqual(last.usedRowCount(visibleSlots: 6), 1, "移除: 全空时平时仍按一行留高")
        expectEqual(last.visibleRow(0, visibleSlots: 6, available: all), [], "移除: 全空时平时一格都不画")
        expectEqual(last.editCells(0, visibleSlots: 6).count, 6, "移除: 全空时编辑里照样画出空格好往里加")
        expectEqual(last.firstEmpty(visibleSlots: 6)?.slot, 0, "移除: 全空时「+」加进最右一格")
    }

    // ---- 添加 ----
    do {
        let slots = S(rows: [[.close, nil, .settings]])
        expectEqual(slots.firstEmpty(visibleSlots: 4).map { [$0.row, $0.slot] }, [0, 1], "添加: 第一个空格先找第一行从右往左")
        expectEqual(slots.editAdding(.lyricsWindow, row: nil, slot: nil, visibleSlots: 4).rows[0][1], .lyricsWindow,
                    "添加: 没给格子放进第一个空格(同设置编辑区点一下)")
        expectEqual(slots.editAdding(.lyricsWindow, row: 1, slot: 2, visibleSlots: 4).rows[1][2], .lyricsWindow, "添加: 给了格子放进那一格")
        expectEqual(slots.editAdding(.lyricsWindow, row: 0, slot: 5, visibleSlots: 4), slots, "添加: 指到灰格不放")
        expectEqual(slots.editAdding(.close, row: 1, slot: 0, visibleSlots: 4).rows.map { $0.prefix(1).map { $0 } }, [[nil], [.close]],
                    "添加: 已在别处的键挪过来,原处空出")
        let twoDividers = slots.editAdding(.divider, row: nil, slot: nil, visibleSlots: 4).editAdding(.divider, row: nil, slot: nil, visibleSlots: 4)
        expectEqual(twoDividers.rows[0].filter { $0 == .divider }.count, 2, "添加: 分隔线可以放不止一条")
        let full = S(rows: [[.close, .settings], [.favorite, .lastfm]])
        expectEqual(full.firstEmpty(visibleSlots: 2).map { [$0.row, $0.slot] } ?? [], [], "加到满: 两行看得见的都满时没有空格")
        expectEqual(full.editAdding(.lyricsWindow, row: nil, slot: nil, visibleSlots: 2), full, "加到满: 再加不变")
        expectEqual(S(rows: [[.close, .settings]]).firstEmpty(visibleSlots: 2).map { [$0.row, $0.slot] }, [1, 0],
                    "加到满: 第一行满了加进第二行最右一格")
        // 「+」列表:看得见的格子里的键不列,灰格里的照样列,分隔线总在。
        let hidden = S(rows: [[.close, nil, nil, .lyricsManager]])
        let addable = hidden.addable(visibleSlots: 2)
        expectEqual([addable.contains(.close), addable.contains(.lyricsManager), addable.contains(.divider), addable.contains(.settings)],
                    [false, true, true, true], "「+」列表: 灰格里的键也列出来,看得见的不列")
        expectEqual(addable.filter { $0 != .divider }, NotchQuickAction.paletteOrder.filter { $0 != .divider && $0 != .close },
                    "「+」列表: 按候选栏顺序")
        expectEqual(hidden.editAdding(.lyricsManager, row: nil, slot: nil, visibleSlots: 2).rows[0].prefix(4).map { $0 },
                    [.close, .lyricsManager, nil, nil], "「+」列表: 选了灰格里的键,挪进看得见的空格、灰格空出")
    }

    // ---- 移动(对调) ----
    do {
        let slots = S(rows: [[.close, .settings, .divider, nil]])
        expectEqual(slots.editMoving(fromRow: 0, fromSlot: 0, toRow: 0, toSlot: 1, visibleSlots: 4).rows[0].prefix(2).map { $0 },
                    [.settings, .close], "移动: 拖到有键的格子是对调")
        expectEqual(slots.editMoving(fromRow: 0, fromSlot: 0, toRow: 0, toSlot: 3, visibleSlots: 4).rows[0].prefix(4).map { $0 },
                    [nil, .settings, .divider, .close], "移动: 拖到空格是挪过去、原处空出")
        expectEqual(slots.editMoving(fromRow: 0, fromSlot: 2, toRow: 1, toSlot: 0, visibleSlots: 4).rows[1][0], .divider,
                    "移动: 分隔线能拖,能拖到第二行")
        expectEqual(slots.editMoving(fromRow: 0, fromSlot: 3, toRow: 0, toSlot: 0, visibleSlots: 4), slots, "移动: 空格不能拖")
        expectEqual(slots.editMoving(fromRow: 0, fromSlot: 0, toRow: 0, toSlot: 4, visibleSlots: 4), slots, "移动: 拖到灰格不动")
        expectEqual(S(rows: [[.close, nil, nil, nil, .settings]]).editMoving(fromRow: 0, fromSlot: 4, toRow: 0, toSlot: 1, visibleSlots: 3),
                    S(rows: [[.close, nil, nil, nil, .settings]]), "移动: 从灰格拖出来也不认")
        expectEqual(slots.editMoving(fromRow: 0, fromSlot: 0, toRow: 2, toSlot: 0, visibleSlots: 4), slots, "移动: 越界的行不动")
    }

    // ---- 指针落在哪一格 ----
    do {
        let gap = 2.0
        func at(_ x: Double, _ y: Double, _ n: Int = 4) -> [Int]? {
            E.slot(at: CGPoint(x: x, y: y), visibleSlots: n, rowSpacing: gap).map { [$0.row, $0.slot] }
        }
        // 4 格宽 94:最右一格 x 72…94、最左一格 0…22;两行 22 + 2 + 22 = 46 高。
        expectEqual(at(93, 5), [0, 0], "落格: 最右一格是第 0 格")
        expectEqual(at(1, 5), [0, 3], "落格: 最左一格")
        expectEqual(at(71, 5), [0, 0], "落格: 格与格之间的缝归右边那一格")
        expectEqual(at(50, 30), [1, 1], "落格: 第二行")
        expectEqual(at(50, 22.9), [0, 1], "落格: 两行之间的缝按中线分")
        expectEqual(at(-1, 5), nil, "落格: 左边灰格那一侧不认")
        expectEqual(at(95, 5), nil, "落格: 右边出界不认")
        expectEqual(at(50, 47), nil, "落格: 下面出界不认")
        expectEqual(at(50, -1), nil, "落格: 上面出界不认")
        expectEqual(at(5, 5, 0), nil, "落格: 一格都看不见时不认")
    }

    // ---- 手势判定与退出条件 ----
    do {
        expectEqual([E.pointerDown(.secondary, inRow: true, editing: false, canEnter: true),
                     E.pointerDown(.primary, inRow: true, editing: false, canEnter: true),
                     E.pointerDown(.secondary, inRow: false, editing: false, canEnter: true),
                     E.pointerDown(.primary, inRow: false, editing: false, canEnter: true),
                     E.pointerDown(.secondary, inRow: true, editing: false, canEnter: false)],
                    [.enter, .armHold, .pass, .pass, .pass],
                    "手势: 那排上右键进编辑、左键开始等长按;别处和不能进时照常")
        expectEqual([E.pointerDown(.secondary, inRow: true, editing: true, canEnter: true),
                     E.pointerDown(.secondary, inRow: false, editing: true, canEnter: true),
                     E.pointerDown(.primary, inRow: false, editing: true, canEnter: true),
                     E.pointerDown(.primary, inRow: true, editing: true, canEnter: true),
                     E.pointerDown(.primary, inRow: false, editing: true, canEnter: false)],
                    [.exit, .exit, .exit, .pass, .exit],
                    "退出: 编辑中再右键、点那排以外退出;点那排上(×、「+」、拖动)照常")
        expectEqual([E.holdStillCounts(from: .zero, to: CGPoint(x: 3, y: 2)), E.holdStillCounts(from: .zero, to: CGPoint(x: 4, y: 3))],
                    [true, false], "长按: 按住期间挪出 4pt 就不算")
        expectEqual(E.holdSeconds, 0.35, "长按: 跟菜单栏面板格子同一档")
        expectEqual([E.isRepeatedPress(previous: nil, now: 10), E.isRepeatedPress(previous: 10, now: 10),
                     E.isRepeatedPress(previous: 10, now: 10.05), E.isRepeatedPress(previous: 10, now: 10.2),
                     E.isRepeatedPress(previous: 10.2, now: 10)],
                    [false, true, true, false, false], "右键: 同一下派发两次当一下,隔开的两下照常")
        expectEqual([E.shouldCountDownLeave(editing: true, cardHovered: false, addPanelHovered: false, dragging: false),
                     E.shouldCountDownLeave(editing: true, cardHovered: true, addPanelHovered: false, dragging: false),
                     E.shouldCountDownLeave(editing: true, cardHovered: false, addPanelHovered: true, dragging: false),
                     E.shouldCountDownLeave(editing: true, cardHovered: false, addPanelHovered: false, dragging: true),
                     E.shouldCountDownLeave(editing: false, cardHovered: false, addPanelHovered: false, dragging: false)],
                    [true, false, false, false, false],
                    "退出: 指针离开卡片和「+」列表、没在拖时才倒数")
        func allowed(visible: Bool = true, surface: Bool = true, track: Bool = true, quick: Bool = true, prompt: Bool = false) -> Bool {
            E.allowed(visible: visible, surfaceVisible: surface, hasTrack: track, showsQuickActions: quick, idlePromptShowing: prompt)
        }
        expectEqual([allowed(), allowed(visible: false), allowed(surface: false), allowed(quick: false),
                     allowed(track: false, quick: false)],
                    [true, false, false, false, false], "退出: 灵动岛关了 / 看不见、关了快捷操作都不许编辑")
        expectEqual([allowed(track: false), allowed(track: false, prompt: true), allowed(prompt: true)], [true, false, true],
                    "退出: 没有曲目时那排在空闲卡片上照样能编辑,空闲卡片换成新播放器提议时不行")
    }

    // ---- 源码契约 ----
    let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func read(_ path: String) -> String { (try? String(contentsOf: base.appendingPathComponent(path), encoding: .utf8)) ?? "" }
    let controller = read("lyrimuse/UI/NotchLyricsWindowController.swift")
    let grid = read("lyrimuse/UI/NotchQuickEdit.swift")
    let expanded = read("lyrimuse/UI/NotchLyricsView+Expanded.swift")
    let window = read("lyrimuse/UI/NotchLyricsWindow.swift")
    let debug = read("lyrimuse/Settings/DebugDeepLinks.swift")
    do {
        // 真手势和深链走同一个入口。
        let handler = sourceBody("private func handlePointerButton(", in: controller)
        expectEqual(sourceHas(handler, "enterQuickEdit(.rightClick)") && sourceHas(handler, "exitQuickEdit(secondary ? .rightClick : .blankClick)")
                    && sourceHas(sourceBody("private func armQuickHold(", in: controller), "self.enterQuickEdit(.longPress)"), true,
                    "同一入口: 右键、长按、点别处走 enterQuickEdit / exitQuickEdit")
        expectEqual(sourceHas(grid, "controller.quickEditRemove(cell)") && sourceHas(grid, "controller.quickEditMove(cell, to: to)")
                    && sourceHas(grid, "controller.toggleQuickAddPanel()")
                    && sourceHas(controller, "onPick: { [weak self] action in self?.quickEditAdd(action, at: nil) }"), true,
                    "同一入口: ×、拖动松手、「+」、列表里点一颗各调控制器那一个函数")
        let route = sourceBody("case let .notchQuickEdit(command):", in: debug)
        expectEqual(["notch.enterQuickEdit(.debug)", "notch.exitQuickEdit(.debug)", "notch.quickEditRemove(cell)",
                     "notch.quickEditAdd(action, at: cell)", "notch.quickEditMove(from, to: to)", "notch.setQuickAddPanel(open: open)",
                     "notch.setQuickEditDragging(on)"]
                        .allSatisfy { sourceHas(route, $0) }, true,
                    "同一入口: 深链调的是同几个函数")
        expectEqual(sourceHas(sourceBody("func setQuickEditDragging(", in: controller),
                              "guard dragging != quickEditDragging, quickEditing || !dragging else { return }"), true,
                    "同一入口: 没在编辑时拖动中的样子不开")
        let editGrid = sourceBody("struct NotchQuickEditGrid: View", in: grid), editCellBody = sourceBody("private func editCell(", in: grid)
        expectEqual(sourceHas(editGrid, "let dragging = drag != nil || controller.quickEditDragging")
                    && sourceHas(editGrid, "let shown = slots.editShownCount(row, visibleSlots: visibleSlots, dragging: dragging)")
                    && sourceHas(editCellBody, ".opacity(shown || action != nil ? 1 : 0)")
                    && sourceHas(editCellBody, ".allowsHitTesting(shown || action != nil)"),
                    true, "空格: 拖着(真拖动或深链)时全画,平时不画的空格调透明、不接指针")
        expectEqual(sourceHas(editGrid, "let span = slots.editSpan(visibleSlots: visibleSlots, dragging: dragging)")
                    && sourceHas(editGrid, ".fixedSize(horizontal: true, vertical: false)\n.frame(width: CGFloat(NotchQuickEdit.cellsWidth(span)), alignment: .trailing)")
                    && (editGrid.range(of: ".coordinateSpace(.named(Self.space))")?.lowerBound ?? editGrid.endIndex)
                        < (editGrid.range(of: ".fixedSize(horizontal: true, vertical: false)")?.lowerBound ?? editGrid.startIndex),
                    true, "「+」: 格子那一块对外只报画出来的格宽,「+」紧挨着;落格坐标系仍是全部看得见的格子")
        expectEqual(sourceHas(editGrid, "let motion: Animation? = reduceMotion || !dragging ? nil : .easeOut(duration: 0.15)")
                    && sourceHas(editGrid, ".animation(motion, value: span)") && sourceHas(editCellBody, ".animation(motion, value: shown)"),
                    true, "「+」: 只在拖动开始时补间,松手、改格子、减弱动态效果时直接跳")
        expectEqual(sourceHas(grid, ".onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).midX } action: { controller.quickAddAnchorMoved(midX: $0) }")
                    && sourceHas(sourceBody("func quickAddAnchorMoved(midX: CGFloat)", in: controller), "NotchQuickAddPanel.shared.follow(anchorMidX: x, owner: window)")
                    && !sourceBody("func quickAddAnchorMoved(midX: CGFloat)", in: controller).contains("quickAddScreenRect")
                    && sourceHas(read("lyrimuse/UI/NotchPreviewChrome.swift"), "func quickAddAnchorMoved(midX: CGFloat) {}"),
                    true, "「+」: 挪了位置时开着的列表横向跟过去,预览里空实现")
        expectEqual(sourceHas(read("lyrimuse/UI/NotchPreviewChrome.swift"), "var quickEditDragging: Bool { false }"), true,
                    "预览: 恒不在拖")
        expectEqual(sourceHas(sourceBody("func toggleQuickAddPanel()", in: controller), "setQuickAddPanel(open: !quickAddPanelOpen)"), true,
                    "同一入口: 点「+」和 add-panel= 走 setQuickAddPanel")
        expectEqual(["func quickEditRemove(", "func quickEditMove(", "func quickEditAdd(", "func setQuickAddPanel("].allSatisfy {
                        sourceHas(sourceBody($0, in: controller), "guard quickEditing") }, true,
                    "同一入口: 没在编辑时改格子、开列表都不做")
        // 窗口那层把鼠标键交给控制器,吞不吞看返回值。
        expectEqual(sourceHas(window, "case .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown:\nif onPointerButton?(event) == true { return }")
                    && sourceHas(controller, "panel.onPointerButton = { [weak self] event in self?.handlePointerButton(event) ?? false }")
                    && sourceHas(controller, "replacement.onPointerButton = { [weak self] event in self?.handlePointerButton(event) ?? false }"), true,
                    "手势: 主窗口和换桌面换出来的窗口都接上")
        expectEqual(sourceHas(handler, "if event.type == .rightMouseDown {\nif NotchQuickEdit.isRepeatedPress(previous: lastQuickPressTime, now: event.timestamp) { return true }"),
                    true, "右键: 重复派发的那一下丢掉,只认右键")
        let finder = sourceBody("func quickMarkerRects(", in: window)
        expectEqual(sourceHas(finder, "var stack = contentView.map { [$0] } ?? []")
                    && sourceHas(finder, "marker.kind == kind, !marker.isHiddenOrHasHiddenAncestor")
                    && !window.contains("weak var quickRowMarker"), true,
                    "手势: 按下时在视图树里现找标记,不记引用(进出编辑时新旧两份先后不定)")
        expectEqual(sourceHas(expanded, ".background(NotchQuickEditMarker(kind: .row).padding(-6))")
                    && sourceHas(grid, ".background(NotchQuickEditMarker(kind: .add))"), true,
                    "手势: 那排和「+」垫标记,窗口按它认按在哪")
        // 长按到点后松手不补放那颗键的动作。
        expectEqual(sourceHas(sourceBody("private func quickActionButton(", in: expanded), "guard !controller.quickEditing else { return }\naction()"), true,
                    "长按: 进了编辑后松手不补放键的动作")
        // 编辑期间卡片撑着展开、头部两行。
        expectEqual(sourceHas(sourceBody("private func refreshExpanded()", in: controller), "|| menuBarPanelHold || quickEditing"), true,
                    "不收起: 编辑期间是展开的一个输入")
        expectEqual(sourceHas(read("lyrimuse/UI/NotchChromeSource.swift"),
                              "expandedQuickActionRows: NotchQuickEdit.shownRowCount(quickSlots, visibleSlots: expandedQuickVisibleSlots, editing: quickEditing)"),
                    true, "不收起: 编辑时头部按两行留高")
        let enter = sourceBody("func enterQuickEdit(", in: controller), exit = sourceBody("func exitQuickEdit(", in: controller)
        expectEqual(sourceHas(enter, "recomputeGeometry(animate: false)") && sourceHas(exit, "recomputeGeometry(animate: false)")
                    && sourceHas(enter, "guard !quickEditing, quickEditAllowed else { return }"), true,
                    "进出: 行数变了重算窗口高度;不许编辑时不进")
        // 退出条件接线。
        expectEqual(sourceHas(sourceBody("private func syncQuickEditLeave()", in: controller),
                              "NotchQuickEdit.shouldCountDownLeave(editing: quickEditing, cardHovered: cardInUse,\naddPanelHovered: quickAddHovered, dragging: quickEditDragging)")
                    && sourceHas(controller, "if !cardHovered { hoverSuppressedUntilLeave = false }\nsyncQuickEditLeave()")
                    && sourceHas(controller, "self.exitQuickEdit(.pointerLeft)"), true,
                    "退出: 指针离开卡片后倒数退出,卡片悬停一变就重判")
        expectEqual(sourceHas(controller, ".map { NotchQuickEdit.allowed(visible: $0.0, surfaceVisible: $0.1, hasTrack: $0.2, showsQuickActions: $0.3,\nidlePromptShowing: $1.promptShowing) }")
                    && sourceHas(controller, "if !allowed { self?.exitQuickEdit(.unavailable) }"), true,
                    "退出: 那排没了就退出")
        expectEqual(sourceHas(controller, "$hasTrack.removeDuplicates().dropFirst()\n.sink { [weak self] _ in self?.exitQuickEdit(.unavailable) }"), true,
                    "退出: 有没有曲目一变那排换了地方,退出编辑")
        // 编辑里的放、移、对调和「+」列表按此刻画着的那排认格子(有曲目头部、没有空闲卡片),别写回只认头部的数。
        for fn in ["func quickEditRemove(", "func quickEditMove(", "func quickEditAdd(", "func setQuickAddPanel("] {
            let body = sourceBody(fn, in: controller)
            expectEqual(sourceHas(body, "quickVisibleSlots") && !body.contains("expandedQuickVisibleSlots"), true,
                        "空闲卡片编辑: \(fn) 按 quickVisibleSlots 认格子")
        }
        expectEqual(sourceHas(exit, "NotchQuickAddPanel.shared.close(ifOwner: window)"), true, "退出: 一并关掉「+」列表")
        // 拖动被系统取消(不走 onEnded)时也要复位:状态放在 @GestureState 里,开始 / 结束都按它的有无告诉控制器。
        let gridBody = sourceBody("struct NotchQuickEditGrid: View", in: grid)
        expectEqual([sourceHas(gridBody, "@GestureState private var drag: Drag?"),
                     sourceHas(gridBody, ".onChange(of: drag != nil) { _, dragging in controller.setQuickEditDragging(dragging) }"),
                     sourceHas(gridBody, ".onDisappear { controller.setQuickEditDragging(false) }"),
                     sourceHas(sourceBody("private func dragGesture(", in: gridBody), ".updating($drag) { value, state, _ in"),
                     gridBody.contains("@State private var drag"), gridBody.contains("drag = nil"),
                     gridBody.contains("setQuickEditDragging(true)")],
                    [true, true, true, true, false, false, false],
                    "拖动: 拖动状态只经 @GestureState 写,手势取消时自动复位、控制器同步放开离开倒数")
        expectEqual(sourceHas(sourceBody("private func reassertCardCursor()", in: controller),
                              "(NotchQuickAddPanel.shared.frame(ifOwner: window)?.contains(mouse) ?? false)"), true,
                    "不收起: 指针在「+」列表上不算离开卡片")
        expectEqual(sourceHas(sourceBody("private static func restore()", in: debug), "NotchLyricsWindowController.shared.exitQuickEdit(.debug)"), true,
                    "退出: debug/restore 收掉编辑")
        // 预览里不进编辑。
        let preview = read("lyrimuse/UI/NotchPreviewChrome.swift")
        expectEqual(sourceHas(preview, "var quickEditing: Bool { false }") && sourceHas(preview, "func toggleQuickAddPanel() {}"), true,
                    "预览: 编辑台预览恒不在编辑、动作空实现")
        // 改格子不带动画(05 章决策 134)。
        expectEqual(grid.contains("withAnimation"), false, "动画: 改格子不包 withAnimation")
    }

    // ---- 新文案各语言齐全 ----
    do {
        let catalogText = (try? String(contentsOf: base.deletingLastPathComponent()
            .appendingPathComponent("Localization/Localizable.xcstrings"), encoding: .utf8)) ?? ""
        let strings = ((try? JSONSerialization.jsonObject(with: Data(catalogText.utf8))) as? [String: Any])?["strings"] as? [String: Any] ?? [:]
        func languages(_ key: String) -> Set<String> {
            let locs = (strings[key] as? [String: Any])?["localizations"] as? [String: Any] ?? [:]
            return Set(locs.compactMap { lang, value in
                let unit = (value as? [String: Any])?["stringUnit"] as? [String: Any]
                return ((unit?["value"] as? String) ?? "").isEmpty ? nil : lang
            })
        }
        let reference = languages("空格子").subtracting(["zh-Hans"])
        expectEqual(reference.count >= 15, true, "文案: 参照键至少 15 种语言")
        for key in ["添加按钮", "格子已满", "拖动可调换位置，点按别处完成"] {
            expectEqual(reference.subtracting(languages(key)).sorted(), [], "文案: 「\(key)」各语言齐全")
            expectEqual(sourceHas(grid + expanded + read("lyrimuse/UI/NotchQuickActions.swift"), "L10n.t(\"\(key)\")"), true, "文案: 「\(key)」界面在用")
        }
    }
}

/// 就地编辑进入时那句说明:放在按钮行下面,编辑期间卡片为它多留一条,长的语言折行。见 05 章决策 214。
private func checkQuickEditHint() {
    print("\n== 就地编辑的说明:折行、留高、窗口放得下 ==")
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func ui(_ name: String) -> String {
        (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/UI/" + name), encoding: .utf8)) ?? ""
    }
    let zh = "拖动可调换位置，点按别处完成"
    // 各语言的原文直接读 .strings,译文改长了这里跟着量。
    let texts = UILanguage.packs.map { pack -> (pack: String, text: String) in
        let url = sources.appendingPathComponent("lyrimuse/Resources/\(pack).lproj/Localizable.strings")
        return (pack, NSDictionary(contentsOf: url)?[zh] as? String ?? zh)
    }
    let ru = texts.first { $0.pack.lowercased() == "ru" }?.text ?? ""
    expectEqual(ru.isEmpty || ru == zh, false, "编辑说明: 读到俄语译文")

    // 展开宽 482 时内容区 450;最窄的展开卡 179×32 默认模块 255(内容区 223),两耳不显示又关音浪 211(内容区 179)。
    let bubble = NotchHintBubble.self
    expectEqual([450, 223, 179].map { bubble.lines(zh, maxWidth: $0) }, [[zh], [zh], [zh]], "编辑说明: 中文最窄也是一行,原样不动")
    expectEqual([450, 223].map { bubble.lines(ru, maxWidth: $0).count }, [2, 3], "编辑说明: 俄语默认宽折两行、最窄折三行")
    let limit: CGFloat = 179
    func width(_ line: String) -> CGFloat { (line as NSString).size(withAttributes: [.font: bubble.font]).width }
    expectEqual(texts.filter { item in
        [450, 223, limit].contains { w in
            let lines = bubble.lines(item.text, maxWidth: w)
            return lines.count > bubble.maxLines || lines.contains { width($0) > w - 2 * bubble.horizontalPadding }
        }
    }.map(\.pack), [], "编辑说明: 每种语言在三档宽度下都折得进、不超过 \(bubble.maxLines) 行")
    let words = { (s: String) in s.split(separator: " ").map(String.init) }
    expectEqual(texts.filter { words(bubble.lines($0.text, maxWidth: 223).joined(separator: " ")) != words($0.text) && !$0.text.contains("，") }.map(\.pack)
        .filter { !["ja", "th", "zh-hant", "zh-hans", "ko"].contains($0.lowercased()) }, [], "编辑说明: 折行不丢字、不劈词")
    expectEqual((1...4).map { bubble.height(lineCount: $0) }, [20, 32, 45, 58], "编辑说明: 气泡高度")

    // 空闲卡片:编辑时比原来(两行键 68)多一条,中文 26、俄语 38、最窄俄语 51;不编辑一点不变。
    let shape = NotchIdlePanelShape(showsLastTrack: true, showsQuote: true, promptShowing: false)
    func idle(_ text: String, _ w: CGFloat) -> CGFloat {
        shape.height(actionRows: 2, hintHeight: bubble.height(lineCount: bubble.lines(text, maxWidth: w).count))
    }
    expectEqual([idle(zh, 450), idle(ru, 450), idle(ru, 223)], [94, 106, 119], "编辑说明: 空闲卡片编辑时加高 26 / 38 / 51")
    expectEqual([shape.height(actionRows: 1), shape.height(actionRows: 2), shape.height(actionRows: 1, hintHeight: 0)], [62, 68, 62],
                "编辑说明: 没在编辑时空闲卡片高度不变")
    let prompt = NotchIdlePanelShape(showsLastTrack: true, showsQuote: true, promptShowing: true)
    expectEqual(prompt.height(actionRows: 2, hintHeight: 20), 49, "编辑说明: 挂着新播放器提议时不留这一条")

    // 放歌:说明盖在歌词上,常见配置卡片不变高;展开区几乎没东西、说明又折好几行时才长到放得下。
    func playing(hint: CGFloat, controls: Bool = true, scrubber: Bool = true, expanded: Bool = true) -> CGFloat {
        NotchCardLayout(
            metrics: .init(cardPadding: 10, contentInset: 16, collapsedEarWidth: 34, milestonePanelHeight: 76, trackDropHeight: 26,
                           progressLineStrip: 4),
            isCollapsed: false, isExpanded: expanded, notchWidth: 179, contentTopInset: 32, steadyCardWidth: 255, expandedCardWidth: 482,
            lyricRowHeight: 26, expandedLyricListHeight: 0, hasTrack: true, isAdBreak: false, hasMilestone: false, hasTrackDrop: false,
            transientBannerActive: false, showsProgressLine: false, progressLineStyle: .ears, showsLyrics: true,
            trackHasLyricPreview: false, trackHasScrubber: scrubber, expandedShowsNextLine: false, expandedShowsControls: controls,
            trackInfoShowsArtwork: false, trackInfoShowsTitle: true, trackInfoShowsArtist: true, trackInfoShowsAlbum: true,
            expandedShowsQuickActions: true, expandedQuickActionRows: 2, quickEditHintHeight: hint).cardHeight
    }
    expectEqual([20, 32, 45].map { playing(hint: $0) }, Array(repeating: playing(hint: 0), count: 3), "编辑说明: 放歌时卡片原来就放得下,不变高")
    expectEqual([playing(hint: 0, controls: false, scrubber: false), playing(hint: 45, controls: false, scrubber: false)], [130, 151],
                "编辑说明: 放歌时没有控制键和进度条、折三行,长到放得下")
    expectEqual(playing(hint: 45, expanded: false), playing(hint: 0, expanded: false), "编辑说明: 没展开时不受影响")

    // 窗口:最高那档(折满行数)也放得进;报喜那一项本来就更高,常见配置窗口大小不变。
    do {
        let tallest = bubble.height(lineCount: bubble.maxLines)
        expectEqual([NotchExpandedMetrics.quickEditMaxHeight,
                     shape.height(actionRows: 2, hintHeight: tallest),
                     NotchExpandedMetrics.quickEditMinHeight(trackInfoHeight: 46, hintHeight: tallest)], [132, 132, 132],
                    "编辑说明: 窗口按折满 \(bubble.maxLines) 行留,空闲和放歌都放得进")
    }
    let controller = ui("NotchLyricsWindowController.swift"), chrome = ui("NotchChromeSource.swift")
    let actions = ui("NotchQuickActions.swift"), expandedView = ui("NotchLyricsView+Expanded.swift")
    expectEqual([sourceHas(controller, "geo.notchHeight + NotchExpandedMetrics.quickEditMaxHeight,"),
                 sourceHas(chrome, "quickEditHintHeight: quickEditHintHeight, islandEarGap: island.earGap)"),
                 sourceHas(sourceBody("var quickEditHintHeight: CGFloat {", in: chrome), "guard quickEditing else { return 0 }"),
                 sourceHas(sourceBody("var idleExpandedPanel: some View {", in: expandedView), "rowEdge: .bottom,"),
                 sourceHas(expandedView, "let text = NotchQuickEditHint.text"),
                 sourceHas(actions, "let lines = NotchHintBubble.lines(shown.text, maxWidth: proxy.size.width)"),
                 sourceHas(actions, "NotchHintBubble.lines(text, maxWidth: contentWidth).count"),
                 sourceHas(ui("NotchLyricsView.swift"), "hintWraps: controller.quickEditHintWraps) ? 1 : 0)")],
                Array(repeating: true, count: 8), "编辑说明(契约): 留高和画气泡用同一份文字、同一份折法;空闲卡片上那句在按钮行下面;折了行的盖在歌词上;窗口高度算进去")
}

/// 就地编辑时的层次和键名位置:放歌时那句说明露着才盖到歌词上;空闲卡片上键名放在键下面,不伸进刘海。见 05 章决策 215。
private func checkQuickEditNames() {
    print("\n== 就地编辑:说明盖在歌词上,空闲卡片的键名不被刘海挡 ==")
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func ui(_ name: String) -> String {
        (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/UI/" + name), encoding: .utf8)) ?? ""
    }
    func above(_ showing: Bool, _ wraps: Bool) -> Bool { NotchQuickEdit.headerAboveLyrics(bubbleShowing: showing, hintWraps: wraps) }
    expectEqual([above(true, false), above(false, false), above(false, true), above(true, true)], [true, false, true, true],
                "编辑层次: 气泡露着时盖在歌词上、收掉就还原,折了行的整段编辑都盖着")

    let bubble = NotchHintBubble.self, metrics = NotchExpandedMetrics.self
    let top = metrics.trackInfoTopSpacing
    // 两行键顶着面板上沿,第一行往上弹的话,气泡里的字有这么高伸到刘海下沿以上(跟刘海多高无关)。
    expectEqual(bubble.gap + bubble.height(lineCount: 1) - bubble.verticalPadding - top, 10, "编辑键名: 第一行往上弹,字伸进刘海 10pt")

    // 往下弹:每种语言、每颗键的名字,第二行键下面那一条都放得下,不伸出卡片。内容区 179 那么窄时一格都画不出,只有「+」和左边另画的两颗。
    let zh = "拖动可调换位置，点按别处完成"
    let nameKeys = sourceBody("var displayName: String", in: ui("NotchQuickActionsEditor.swift"))
        .components(separatedBy: "L10n.t(\"").dropFirst().compactMap { $0.components(separatedBy: "\"").first } + ["添加按钮", "格子已满", "继续播放"]
    let narrowKeys = ["添加按钮", "格子已满", "继续播放", "打开菜单栏面板"]
    expectEqual(nameKeys.count >= NotchQuickAction.allCases.count + 3, true, "编辑键名: 读到每颗键的名字")
    var outside: [String] = []
    for pack in UILanguage.packs {
        let table = NSDictionary(contentsOf: sources.appendingPathComponent("lyrimuse/Resources/\(pack).lproj/Localizable.strings"))
        for width: CGFloat in [450, 223, 179] {
            func height(_ key: String) -> CGFloat {
                bubble.height(lineCount: bubble.lines(table?[key] as? String ?? key, maxWidth: width).count)
            }
            let room = metrics.quickEditHintStrip(height(zh)) + metrics.idlePanelBottomSpacing
            outside += (width < 223 ? narrowKeys : nameKeys).filter { bubble.gap + height($0) > room }.map { "\(pack) \(Int(width)) \($0)" }
        }
    }
    expectEqual(outside, [], "编辑键名: 往下弹都在卡片里")
    let narrow = NotchQuickIdle.layout(contentWidth: 179, showsLastTrack: true, slots: .default)
    expectEqual([narrow.visibleSlots, narrow.lead.count], [0, 2], "编辑键名: 内容区 179 时画不出格子")

    let view = ui("NotchLyricsView.swift"), expandedView = ui("NotchLyricsView+Expanded.swift"), grid = ui("NotchQuickEdit.swift")
    let panel = sourceBody("var idleExpandedPanel: some View {", in: expandedView)
    expectEqual([sourceHas(view, ".zIndex(NotchQuickEdit.headerAboveLyrics(bubbleShowing: showsHeaderBubble || headerBubbleLingers,"),
                 !sourceHas(sourceBody("private var showsHeaderBubble: Bool {", in: view), "quickEditing"),
                 sourceHas(sourceBody("private func trackHeaderBubbleFade() async {", in: view),
                           "guard headerBubbleLingers else { return }\ntry? await Task.sleep(for: .seconds(QuickActionTooltipOverlay.fadeSeconds))\nif Task.isCancelled { return }\nheaderBubbleLingers = false"),
                 sourceHas(panel, "edge: controller.quickEditing ? .bottom : .top, rowEdge: .bottom,"),
                 sourceHas(grid, "NotchDebugHover.hintKeys) { setHovered($0 == hintKey(cell),"),
                 sourceHas(sourceBody("private func fillOpacity(_ hint: QuickActionHint) -> Double {", in: ui("NotchQuickActions.swift")),
                           "if hint.key == NotchQuickActionsTip.anchorKey, hint.text == NotchQuickEditHint.text { return 0.92 }\nreturn coversLyrics ? 0.85 : 0.78")],
                Array(repeating: true, count: 6), "编辑层次与键名(契约): 说明和每一格的名字露着都提头部、淡完再放回,说明的底比键名的实;空闲卡片编辑时键名往下弹;深链能指到编辑格")
}

/// 平时(没在编辑)指着键弹的名字:空闲卡片上往上弹的让到刘海下沿以下,放歌时往下弹的盖在歌词上面。见 05 章决策 216。
private func checkHoverNames() {
    print("\n== 平时的键名:空闲卡片躲开刘海,放歌时盖在歌词上 ==")
    let bubble = NotchHintBubble.self, metrics = NotchExpandedMetrics.self
    let row = metrics.trackInfoActionsHeight, height = bubble.height(lineCount: 1)
    // 坐标原点是面板内容的左上角,刘海下沿在它上面 `trackInfoTopSpacing`,内容区 450 宽、刘海 179 宽居中。
    let notch: ClosedRange<CGFloat> = 135.5...314.5, bottom = -metrics.trackInfoTopSpacing
    func top(keyTop: CGFloat, left: CGFloat = 200, width: CGFloat = 60, notch: ClosedRange<CGFloat>? = notch) -> CGFloat {
        bubble.topClearingNotch(keyTop - bubble.gap - height, left: left, width: width, notch: notch, notchBottom: bottom)
    }
    /// 比照常摆的位置往下让了多少。
    func shift(_ keyTop: CGFloat, left: CGFloat = 200, width: CGFloat = 60, notch: ClosedRange<CGFloat>? = notch) -> CGFloat {
        top(keyTop: keyTop, left: left, width: width, notch: notch) - (keyTop - bubble.gap - height)
    }
    expectEqual([10, 5, 3, 0].map { shift($0) }, [0, 5, 7, 10], "键名躲刘海: 有歌词句不动,没有歌词句让 5、从没放过歌 7、两行键的第一行 10")
    expectEqual([0, 3, 5, 10, 24].map { top(keyTop: $0) + bubble.verticalPadding >= bottom }, Array(repeating: true, count: 5), "键名躲刘海: 字都在刘海下沿以下")
    expectEqual([shift(0, left: 320), shift(0, left: 308), shift(0, left: 307), shift(0, left: 82), shift(0, left: 83)], [0, 0, 10, 0, 10],
                "键名躲刘海: 字横着碰不到刘海的不动")
    expectEqual([shift(0, notch: nil), shift(3, notch: nil)], [0, 0], "键名躲刘海: 没有真刘海的屏不动")
    // 让得最多的时候也不压到键的字形(11pt,在 22pt 的格子正中)。
    expectEqual(top(keyTop: 0) + height <= (row - bubble.fontSize) / 2, true, "键名躲刘海: 两行键时只压到第一行格子的上沿,不碰图标")
    let wrapped = -bubble.gap - bubble.height(lineCount: 2)
    expectEqual(bubble.topClearingNotch(wrapped, left: 200, width: 60, notch: notch, notchBottom: bottom) - wrapped, bubble.maxNotchShift,
                "键名躲刘海: 折成两行的名字也最多让 10")

    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func ui(_ name: String) -> String {
        (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/UI/" + name), encoding: .utf8)) ?? ""
    }
    let view = ui("NotchLyricsView.swift"), expandedView = ui("NotchLyricsView+Expanded.swift"), overlay = ui("NotchQuickActions.swift")
    let bubbleRule = sourceBody("private var showsHeaderBubble: Bool {", in: view)
    expectEqual([sourceHas(sourceBody("var idleExpandedPanel: some View {", in: expandedView), "notchWidth: controller.coveredTopWidth))"),
                 sourceHas(sourceBody("private func unknownPlayerPanel(_ offer: NotchUnknownPlayerPrompt.Offer) -> some View {", in: view), "notchWidth: notchWidth))"),
                 sourceHas(overlay, "notch: notchSpan(width: proxy.size.width), notchBottom: -NotchExpandedMetrics.trackInfoTopSpacing)"),
                 sourceHas(overlay, "notchWidth > 0 ? (width - notchWidth) / 2...(width + notchWidth) / 2 : nil")],
                Array(repeating: true, count: 4), "键名躲刘海(契约): 空闲卡片和新播放器提议那块都传顶行中间看不见的宽度")
    expectEqual([sourceHas(bubbleRule, "!key.hasPrefix(QuickActionHint.transportKeyPrefix)"),
                 sourceHas(bubbleRule, "guard let key = shownQuickActionTooltip?.key else { return false }"),
                 sourceHas(sourceBody("var trackInfoHeader: some View {", in: expandedView), "coversLyrics: true))"),
                 expandedView.components(separatedBy: "hintKey: \"transport.").count == 4],
                Array(repeating: true, count: 4), "键名盖歌词(契约): 头部那排的气泡露着就提到歌词上面,在不在编辑都一样;播放控制那三颗不算")
}
