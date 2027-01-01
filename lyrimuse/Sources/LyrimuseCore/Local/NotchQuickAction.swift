import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 灵动岛展开卡头部右侧快捷操作里能放的东西:一颗键或一条分隔线。放在哪一格由 `NotchQuickSlots` 管,
/// 画法和动作在 App 侧 `NotchLyricsView.trackInfoQuickActions`。见 05 章决策 130～135。
public enum NotchQuickAction: String, CaseIterable, Codable, Sendable {
    case favorite
    case searchLyrics = "search-lyrics"
    case toggleLyrics = "toggle-lyrics"
    case lyricsWindow = "lyrics-window"
    case lyricsManager = "lyrics-manager"
    case shareLyrics = "share-lyrics"
    case toggleOverlay = "toggle-overlay"
    case openPlayer = "open-player"
    case lastfm
    case settings
    case close
    case previous
    case playPause = "play-pause"
    case next
    case shuffle
    case repeatMode = "repeat"
    case lyricsAdvance = "lyrics-advance"
    case lyricsDelay = "lyrics-delay"
    case lyricsOffsetReset = "lyrics-offset-reset"
    case menuBarLyrics = "menubar-lyrics"
    case hideAllLyrics = "hide-all-lyrics"
    case lockOverlay = "lock-overlay"
    case seekBackward = "seek-backward"
    case seekForward = "seek-forward"
    case volumeDown = "volume-down"
    case volumeUp = "volume-up"
    case mute
    case copyLine = "copy-line"
    case secondaryLine = "secondary-line"
    case karaoke
    case lyricsWindowMini = "lyrics-window-mini"
    case lastfmLove = "lastfm-love"
    /// 打开 / 收起菜单栏面板,可选、默认不放(05 章决策 166)。
    case menuBarPanel = "menubar-panel"
    /// 分组竖线,占一整格,可以放不止一条。
    case divider

    public var isDivider: Bool { self == .divider }

    /// 画不出时仍占着那一格:「拷贝当前歌词」在前奏里(第一句之前)没有字,跟着收放的话第一句一出来旁边的键就要挪一格。
    public var keepsPlaceWhenUnavailable: Bool { self == .copyLine }

    /// 设置里「可添加」那一栏分几组。
    public enum PaletteGroup: CaseIterable, Sendable {
        case playback, lyrics, surfaces, other
    }

    /// 设置里「可添加」那一栏的顺序(组内按这个排)。
    public static let paletteOrder: [NotchQuickAction] = [
        .previous, .playPause, .next, .seekBackward, .seekForward, .shuffle, .repeatMode, .favorite,
        .volumeDown, .volumeUp, .mute,
        .searchLyrics, .toggleLyrics, .copyLine, .secondaryLine, .karaoke,
        .lyricsAdvance, .lyricsDelay, .lyricsOffsetReset,
        .lyricsWindow, .lyricsWindowMini, .lyricsManager, .shareLyrics, .toggleOverlay, .lockOverlay, .menuBarLyrics,
        .menuBarPanel, .hideAllLyrics, .openPlayer,
        .lastfm, .lastfmLove, .settings, .close, .divider,
    ]

    /// 快退 / 快进一下跳多少毫秒。
    public static let seekStepMs = 10_000
    /// 音量加 / 减一下改多少(0~100)。
    public static let volumeStep = 10

    /// 「切换副行」点一下换到哪一档:按 `LyricSecondaryLine.allCases` 的顺序往后轮,最后一档回到第一档。
    public static func nextSecondaryLine(after current: LyricSecondaryLine) -> LyricSecondaryLine {
        let all = LyricSecondaryLine.allCases
        guard let i = all.firstIndex(of: current) else { return all[0] }
        return all[(i + 1) % all.count]
    }

    /// 快退 / 快进之后落在哪:按当前位置加减一步,夹在 0 到时长之间(不知道时长只夹 0)。
    public static func seekTarget(from positionMs: Int, forward: Bool, durationMs: Int?) -> Int {
        let target = positionMs + (forward ? seekStepMs : -seekStepMs)
        guard let durationMs, durationMs > 0 else { return max(0, target) }
        return min(max(0, target), durationMs)
    }

    public var paletteGroup: PaletteGroup {
        switch self {
        case .previous, .playPause, .next, .seekBackward, .seekForward, .shuffle, .repeatMode, .favorite,
             .volumeDown, .volumeUp, .mute:
            return .playback
        case .searchLyrics, .toggleLyrics, .copyLine, .secondaryLine, .karaoke,
             .lyricsAdvance, .lyricsDelay, .lyricsOffsetReset:
            return .lyrics
        case .lyricsWindow, .lyricsWindowMini, .lyricsManager, .shareLyrics, .toggleOverlay, .lockOverlay, .menuBarLyrics,
             .menuBarPanel, .hideAllLyrics, .openPlayer:
            return .surfaces
        case .lastfm, .lastfmLove, .settings, .close, .divider: return .other
        }
    }

    /// 一格的宽(同 `NotchExpandedMetrics.trackInfoActionsHeight` 的命中尺寸)、格与格之间的间距。
    /// App 侧画法用的是同一组数,两处要一起改。
    public static let cellWidth: Double = 22
    public static let cellSpacing: Double = 2
    /// 歌名歌手那一列至少留多宽(约 8 个汉字);格子装不下时让的是格子,不是这一列。
    public static let minTextWidth: Double = 120
    /// 头部里封面、文字、按钮区之间的间距(`trackInfoHeader` 的 HStack)。
    public static let headerSpacing: Double = 8

    /// 头部给按钮区留多宽:内容区宽减去封面、歌名歌手那一列的最小宽和它们之间的间距。四项文字全关时那一列是个空的、撑满的
    /// VStack(把按钮推到右端),宽可以是 0,它跟按钮区之间那份间距照样占着,所以总要扣(05 章决策 186)。
    public static func capacity(contentWidth: Double, showsArtwork: Bool, showsText: Bool, artworkSide: Double) -> Double {
        var used = headerSpacing
        if showsArtwork { used += artworkSide + headerSpacing }
        if showsText { used += minTextWidth }
        return max(0, contentWidth - used)
    }

    /// 这么宽一行能摆几格。
    public static func slotsThatFit(capacity: Double) -> Int {
        max(0, Int((capacity + cellSpacing) / (cellWidth + cellSpacing)))
    }
}

/// 快捷操作的格子:两行,每行固定一串格子,每格放一颗键、一条分隔线或空着(中间空着就是留白)。格子从**右边**数起
/// (`rows[r][0]` 是最右那格),跟灵动岛上这块靠右对齐一致:卡片变窄时少掉的是最左边那几格,右边的位置不挪。
/// 一颗键最多出现一次。存 `np:notchQuickActionSlots`(两个字符串数组,空格是 "")。见 05 章决策 132。
public struct NotchQuickSlots: Equatable, Sendable {
    public static let rowCount = 2
    /// 每行最多存几格。展开宽 800pt、关着封面时一行约 26 格,存 16 格够用;多出的格子不画。
    public static let slotsPerRow = 16

    public private(set) var rows: [[NotchQuickAction?]]

    /// 规整:补齐 / 截到两行、每行 `slotsPerRow` 格;同一颗键只留先出现的那格(第一行从右往左、再第二行)。
    public init(rows: [[NotchQuickAction?]]) {
        var seen = Set<NotchQuickAction>()
        var out: [[NotchQuickAction?]] = []
        for r in 0..<Self.rowCount {
            let source = r < rows.count ? rows[r] : []
            out.append((0..<Self.slotsPerRow).map { i -> NotchQuickAction? in
                guard i < source.count, let action = source[i] else { return nil }
                if action.isDivider { return action }
                guard !seen.contains(action) else { return nil }
                seen.insert(action)
                return action
            })
        }
        self.rows = out
    }

    /// 搜索歌词留在可添加列表，已保存的自定义排法照旧。
    public static let `default` = NotchQuickSlots(rows: [
        [.close, .settings, .lastfm, .divider, .toggleLyrics, .favorite],
    ])

    /// 合并到顶行时保持读序，跳过分隔线和中间已有的按键，不动编辑器里的格子。
    public func inlineActions(centeredControls: Bool) -> [NotchQuickAction] {
        rows.flatMap { row in
            row.reversed().compactMap { action in
                guard let action, !action.isDivider else { return nil }
                if centeredControls && [.favorite, .previous, .playPause, .next].contains(action) { return nil }
                return action
            }
        }
    }

    public func setting(_ action: NotchQuickAction, visible: Bool) -> NotchQuickSlots {
        guard visible != placed.contains(action) else { return self }
        if visible {
            if let slot = Self.default.rows[0].firstIndex(of: action), rows[0][slot] == nil {
                return placing(action, row: 0, slot: slot)
            }
            return addingToFirstEmpty(action, visibleSlots: Self.slotsPerRow)
        }
        return NotchQuickSlots(rows: rows.map { $0.map { $0 == action ? nil : $0 } })
    }

    /// 读设置:有格子就用格子;没有时把旧的一串排法(`np:notchQuickActions`,从左往右、`row-break` 换行)换成格子,
    /// 每行靠右摆、顺序不变;都没有用默认。
    public static func fromStored(_ raw: [[String]]?, legacy: [String]?) -> NotchQuickSlots {
        if let raw {
            return NotchQuickSlots(rows: raw.map { $0.map { NotchQuickAction(rawValue: $0) } })
        }
        guard let legacy else { return .default }
        let cut = legacy.firstIndex(of: "row-break")
        let lines = cut.map { [Array(legacy[..<$0]), Array(legacy[($0 + 1)...])] } ?? [legacy]
        return NotchQuickSlots(rows: lines.map { line in
            line.compactMap { NotchQuickAction(rawValue: $0) }.reversed().map { Optional($0) }
        })
    }

    /// 存设置用的样子:空格写 ""。
    public var stored: [[String]] { rows.map { $0.map { $0?.rawValue ?? "" } } }

    /// 头部按几行留高度:第二行看得见的那几格(`visibleSlots`,按宽度算)里有东西就是两行。不看这一刻哪颗键画得出来 ——
    /// 高度跟着设置走,不因为换了一首没有「喜欢」的歌就抽一下;第二行的键全在看不见的格子里时不空留一行(05 章决策 143)。
    public func usedRowCount(visibleSlots: Int) -> Int {
        rows[1].prefix(min(max(visibleSlots, 0), Self.slotsPerRow)).contains { $0 != nil } ? 2 : 1
    }

    /// 已经放进格子的键(分隔线不算)。
    public var placed: Set<NotchQuickAction> { placed(visibleSlots: Self.slotsPerRow) }

    /// 放在每行最右 `visibleSlots` 格里的键(分隔线不算):一行只画得出这么多格时真正画出来的那些。
    public func placed(visibleSlots: Int) -> Set<NotchQuickAction> {
        let count = min(max(visibleSlots, 0), Self.slotsPerRow)
        return Set(rows.flatMap { $0.prefix(count) }.compactMap { $0 }.filter { !$0.isDivider })
    }

    /// 第 `row` 行最左一格有东西的是第几格(从右数,0 起);整行空是 nil。
    public func lastFilled(row: Int) -> Int? { rows[row].lastIndex { $0 != nil } }

    /// 放进某一格,原来那格的东西被换掉。放的是已经在别处的键时,那一格清空(一颗键只出现一次)。
    public func placing(_ action: NotchQuickAction, row: Int, slot: Int) -> NotchQuickSlots {
        guard rows.indices.contains(row), rows[row].indices.contains(slot) else { return self }
        var next = rows
        if !action.isDivider {
            for r in next.indices { for i in next[r].indices where next[r][i] == action { next[r][i] = nil } }
        }
        next[row][slot] = action
        return NotchQuickSlots(rows: next)
    }

    public func clearing(row: Int, slot: Int) -> NotchQuickSlots {
        guard rows.indices.contains(row), rows[row].indices.contains(slot) else { return self }
        var next = rows
        next[row][slot] = nil
        return NotchQuickSlots(rows: next)
    }

    /// 把一格挪到另一格:目标格原来有东西就跟它对调。
    public func moving(fromRow: Int, fromSlot: Int, toRow: Int, toSlot: Int) -> NotchQuickSlots {
        guard rows.indices.contains(fromRow), rows[fromRow].indices.contains(fromSlot),
              rows.indices.contains(toRow), rows[toRow].indices.contains(toSlot) else { return self }
        var next = rows
        let moved = next[fromRow][fromSlot]
        next[fromRow][fromSlot] = next[toRow][toSlot]
        next[toRow][toSlot] = moved
        return NotchQuickSlots(rows: next)
    }

    /// 点一下「可添加」里的键:放进看得见的格子里第一个空的(第一行从右往左,再第二行);都满了原样返回。
    public func addingToFirstEmpty(_ action: NotchQuickAction, visibleSlots: Int) -> NotchQuickSlots {
        let limit = min(max(visibleSlots, 0), Self.slotsPerRow)
        for r in rows.indices {
            if let i = (0..<limit).first(where: { rows[r][$0] == nil }) { return placing(action, row: r, slot: i) }
        }
        return self
    }

    /// 灵动岛上这一行画什么,**从左往右**:看得见的那几格(`visibleSlots`,按宽度算)里,`available` 为假的键
    /// (播放器没有「喜欢」、没连 Last.fm、广告期间的喜欢)不占位置,左边的键往右补上;用户留的空格照样占一格,左边起头的不画。
    /// 只管画,存着的格子不动:键又能用了还在原来那一格。
    public func visibleRow(_ row: Int, visibleSlots: Int, available: (NotchQuickAction) -> Bool) -> [NotchQuickAction?] {
        visibleCells(row, visibleSlots: visibleSlots, available: available).map(\.action)
    }

    /// 画出来的一格:`slot` 是它在这一行的格号(从右数,`rows[row][slot]`),`action` 为 nil 是空格。
    public struct VisibleCell: Equatable, Sendable {
        public let slot: Int
        public let action: NotchQuickAction?
    }

    /// 同 `visibleRow`,每格带上格号。左边起头那颗键时有时无(「拷贝当前歌词」在第一句出来前后)时从左数的序号整排错位,
    /// 格号不变:画法拿它当这一格的身份,各键自己的悬停状态不会落到别的键上(05 章决策 186)。
    ///
    /// 少了键之后落单的分隔线(两条之间没有键了,或者那一头没有键了)跟着收掉,中间隔着空格也算;键都在时用户怎么摆就怎么画。
    /// 占着格子的「拷贝当前歌词」按有键算:第一句出来前后分隔线不跟着收放,别的键就不会来回挪。
    public func visibleCells(_ row: Int, visibleSlots: Int, available: (NotchQuickAction) -> Bool) -> [VisibleCell] {
        guard rows.indices.contains(row) else { return [] }
        let count = min(max(visibleSlots, 0), Self.slotsPerRow)
        var out: [VisibleCell] = []
        var skipped = false
        // 往左最近的那样东西(空格不算)是不是分隔线;nil = 左边什么都没有。
        var dividerLast: Bool?
        for slot in (0..<count).reversed() {
            guard let action = rows[row][slot] else {
                if !out.isEmpty { out.append(VisibleCell(slot: slot, action: nil)) }
                continue
            }
            if action.isDivider {
                if skipped, dividerLast ?? true { continue }
            } else if !available(action) {
                if action.keepsPlaceWhenUnavailable {
                    if !out.isEmpty { out.append(VisibleCell(slot: slot, action: nil)) }
                    dividerLast = false
                } else {
                    skipped = true
                }
                continue
            }
            out.append(VisibleCell(slot: slot, action: action))
            dividerLast = action.isDivider
            skipped = false
        }
        if skipped, dividerLast == true, let i = out.lastIndex(where: { $0.action?.isDivider == true }) { out.remove(at: i) }
        return out
    }
}

// MARK: - 空闲卡片上那排键

/// 没在放歌时展开出来的「上次播放」卡片右边那排键:跟展开卡头部用同一份格子(`NotchQuickSlots`)、同一套排法(从右数、
/// 靠右对齐、按宽度少最左边几格),就地编辑也是同一个入口。见 05 章决策 204。
public enum NotchQuickIdle {
    /// 一颗键在空闲卡片上怎么画。
    public enum Role: Equatable, Sendable {
        /// 跟放歌时一样画、一样点。
        case same
        /// 播放 / 暂停:换成接着放上次那首(播放器接不上时是「打开 X」)。
        case resume
        /// 只对正在放的那首起作用,没在放歌时没有对象:调灰照画、点了不动,格子位置不变。
        case dimmed
    }

    public static func role(_ action: NotchQuickAction) -> Role {
        switch action {
        case .playPause:
            return .resume
        case .previous, .next, .seekBackward, .seekForward, .shuffle, .repeatMode, .favorite,
             .volumeDown, .volumeUp, .mute, .copyLine, .shareLyrics,
             .lyricsAdvance, .lyricsDelay, .lyricsOffsetReset, .lastfmLove:
            return .dimmed
        case .searchLyrics, .toggleLyrics, .secondaryLine, .karaoke,
             .lyricsWindow, .lyricsWindowMini, .lyricsManager, .toggleOverlay, .lockOverlay, .menuBarLyrics,
             .menuBarPanel, .hideAllLyrics, .openPlayer, .lastfm, .settings, .close, .divider:
            return .same
        }
    }

    /// 关着「快捷操作」时空闲卡片画这一排(从左往右 继续播放 │ 打开菜单栏面板 · 设置 · 关闭):这排键是空闲卡片存在的理由,
    /// 关掉就只剩两行字。不能就地编辑。
    public static let fallback = NotchQuickSlots(rows: [[.close, .settings, .menuBarPanel, .divider, .playPause]])

    /// 空闲卡片按哪份格子画:开着「快捷操作」用放歌时那份,关着用 `fallback`。
    public static func slots(_ slots: NotchQuickSlots, showsQuickActions: Bool) -> NotchQuickSlots {
        showsQuickActions ? slots : fallback
    }

    /// 格子里画不出的话另画在格子左边、再隔一条分隔线的键(从左往右):继续播放是空闲卡片的主操作,打开菜单栏面板是空闲卡片
    /// 原有的常驻键(05 章决策 164)。不写进格子;放在看得见的格子里就只画格子里那颗。`visibleSlots` 是一行画得出几格,
    /// 放在画不出的格子里的照样另画,不然两边都看不到。卡片上用 `layout` 算,它跟看得见几格一起定。
    public static func leadActions(_ slots: NotchQuickSlots, visibleSlots: Int = NotchQuickSlots.slotsPerRow) -> [NotchQuickAction] {
        let shown = slots.placed(visibleSlots: visibleSlots)
        return [NotchQuickAction.playPause, .menuBarPanel].filter { !shown.contains($0) }
    }

    /// 空闲卡片那排左边另画哪几颗、一行看得见几格。两者互相定:左边多画一颗,格子就少画几格,原来看得见的键可能被挤到
    /// 画不出的那段、也要另画。从「格子里根本没放的」起算,左边只增不减,至多三轮定下来(见 05 章决策 206)。
    public static func layout(contentWidth: Double, showsLastTrack: Bool,
                              slots: NotchQuickSlots) -> (lead: [NotchQuickAction], visibleSlots: Int) {
        let capacity = NotchQuickAction.capacity(contentWidth: contentWidth, showsArtwork: showsLastTrack, showsText: true,
                                                 artworkSide: Double(NotchExpandedMetrics.trackInfoArtworkSide))
        var lead = leadActions(slots)
        while true {
            let visible = NotchQuickAction.slotsThatFit(capacity: max(0, capacity - leadWidth(lead.count)))
            let next = leadActions(slots, visibleSlots: visible)
            if next.count <= lead.count { return (lead, visible) }
            lead = next
        }
    }

    /// 格子左边那几颗键连同分隔线占多宽(每颗一格,含跟右边的间距);没有就是 0。
    public static func leadWidth(_ count: Int) -> Double {
        count > 0 ? Double(count + 1) * (NotchQuickAction.cellWidth + NotchQuickAction.cellSpacing) : 0
    }

    /// 一行看得见几格:同展开卡头部的 `capacity` / `slotsThatFit`(文字那一列至少留 `minTextWidth`),封面按有没有上次那首算,
    /// 再扣掉格子左边那几颗键。
    public static func visibleSlots(contentWidth: Double, showsLastTrack: Bool, slots: NotchQuickSlots) -> Int {
        layout(contentWidth: contentWidth, showsLastTrack: showsLastTrack, slots: slots).visibleSlots
    }
}

// MARK: - 灵动岛上就地编辑格子

extension NotchQuickSlots {
    /// 编辑模式下这一行画什么,**从左往右**:看得见的那几格全画(左边起头的空格也画,好往里拖、往里放),画不出的键照样画
    /// (调淡),好让人移掉它。看不见的灰格不画:灵动岛上没有地方放。
    public func editCells(_ row: Int, visibleSlots: Int) -> [VisibleCell] {
        guard rows.indices.contains(row) else { return [] }
        let count = min(max(visibleSlots, 0), Self.slotsPerRow)
        return (0..<count).reversed().map { VisibleCell(slot: $0, action: rows[row][$0]) }
    }

    /// 编辑模式平时每行在最左那颗键左边多画几个空格。
    public static let editSpareSlots = 2

    /// 编辑模式里这一行从最右数画出几格(`editCells` 里格号小于它的画,其余空格占着位置、不画):拖着时看得见的格子全画;
    /// 平时画到这一行最左那颗键、再往左 `editSpareSlots` 格,夹在键之间的空格照画;一颗键都没有的行画最右 `editSpareSlots` 格。
    /// 只看看得见的格子,灰格里的键不算。格子位置、头部高度都不随它变(见 05 章决策 202)。
    public func editShownCount(_ row: Int, visibleSlots: Int, dragging: Bool) -> Int {
        guard rows.indices.contains(row) else { return 0 }
        let count = min(max(visibleSlots, 0), Self.slotsPerRow)
        if dragging { return count }
        let filled = rows[row].prefix(count).lastIndex { $0 != nil }.map { $0 + 1 } ?? 0
        return min(count, filled + Self.editSpareSlots)
    }

    /// 编辑模式里两行格子从最右数占几格宽:两行里画得多的那一行,拖着时看得见的格子全占。「+」紧挨在这几格左边,
    /// 没画的空格不占宽、让给头部文字列(见 05 章决策 205)。
    public func editSpan(visibleSlots: Int, dragging: Bool) -> Int {
        (0..<Self.rowCount).map { editShownCount($0, visibleSlots: visibleSlots, dragging: dragging) }.max() ?? 0
    }

    /// 看得见的格子里第一个空格(第一行从右往左,再第二行);都满是 nil。点「+」里的键放进这一格,同 `addingToFirstEmpty`。
    public func firstEmpty(visibleSlots: Int) -> (row: Int, slot: Int)? {
        let limit = min(max(visibleSlots, 0), Self.slotsPerRow)
        for r in rows.indices {
            if let i = (0..<limit).first(where: { rows[r][$0] == nil }) { return (r, i) }
        }
        return nil
    }

    /// 灵动岛上「+」里列哪些键:候选栏顺序,去掉已经摆在看得见的格子里的键;分隔线总在。放在灰格里的键灵动岛上看不见,照样列出来,
    /// 选了就从灰格挪过来(`placing` 原处清空)。
    public func addable(visibleSlots: Int) -> [NotchQuickAction] {
        let limit = min(max(visibleSlots, 0), Self.slotsPerRow)
        let shown = Set(rows.flatMap { $0.prefix(limit).compactMap { $0 } })
        return NotchQuickAction.paletteOrder.filter { $0.isDivider || !shown.contains($0) }
    }

    /// 编辑模式里点 ×:这一格变空格(同 `clearing`,后面的键不挪),只认看得见的格子。
    public func editClearing(row: Int, slot: Int, visibleSlots: Int) -> NotchQuickSlots {
        guard (0..<min(max(visibleSlots, 0), Self.slotsPerRow)).contains(slot) else { return self }
        return clearing(row: row, slot: slot)
    }

    /// 编辑模式里拖一格到另一格:同 `moving`(对调),但两头都得是看得见的格子,拖的那一格不能是空格;不满足时原样返回。
    public func editMoving(fromRow: Int, fromSlot: Int, toRow: Int, toSlot: Int, visibleSlots: Int) -> NotchQuickSlots {
        let limit = min(max(visibleSlots, 0), Self.slotsPerRow)
        guard rows.indices.contains(fromRow), rows.indices.contains(toRow),
              (0..<limit).contains(fromSlot), (0..<limit).contains(toSlot),
              rows[fromRow][fromSlot] != nil else { return self }
        return moving(fromRow: fromRow, fromSlot: fromSlot, toRow: toRow, toSlot: toSlot)
    }

    /// 编辑模式里放一颗键:给了格子就放进那一格(必须是看得见的格子),没给就放进第一个空格;放不进原样返回。
    public func editAdding(_ action: NotchQuickAction, row: Int?, slot: Int?, visibleSlots: Int) -> NotchQuickSlots {
        guard let row, let slot else { return addingToFirstEmpty(action, visibleSlots: visibleSlots) }
        guard (0..<min(max(visibleSlots, 0), Self.slotsPerRow)).contains(slot) else { return self }
        return placing(action, row: row, slot: slot)
    }
}

/// 灵动岛展开卡头部那排快捷操作的就地编辑:长按或右键那排进入,每颗键左上角一个 ×,格子左边一个「+」,格子之间拖动对调,
/// 点卡片上别处、再右键一次、指针离开卡片一会儿退出。格子规则同设置编辑区(`NotchQuickSlots`)。见 05 章决策 197。
public enum NotchQuickEdit {
    /// 按住多久算长按,同菜单栏面板格子(`TileMouseRouter.holdSeconds`)。
    public static let holdSeconds: Double = 0.35
    /// 按住期间指针挪出这么远就不算长按(当成拖动或手抖之外的移动)。
    public static let holdSlop: Double = 4
    /// 指针离开卡片(和「+」弹出的列表)多久后退出编辑。
    public static let leaveExitSeconds: Double = 1.5
    /// 进入编辑时那句说明停多久。
    public static let hintSeconds: Double = 3
    /// 放歌时头部那层要不要画在歌词上面:从那排键往下弹的气泡(键名,编辑中的也算;一次性提示、进入编辑那句说明)露着时要,不然伸到歌词上的
    /// 那一截被歌词压着读不出来;说明折了行的语言整段编辑都要。别的时候保持歌词在上面。见 05 章决策 215、216、217。
    public static func headerAboveLyrics(bubbleShowing: Bool, hintWraps: Bool) -> Bool {
        bubbleShowing || hintWraps
    }

    /// 编辑模式里两行都画:第二行空着也画出空格,好往里拖、往里放。
    public static let rowCount = NotchQuickSlots.rowCount

    /// `count` 格连同格间距的宽度;0 格是 0。落格几何(`slot(at:)`)和编辑时格子那一块报的宽(`editSpan`)都按它算。
    public static func cellsWidth(_ count: Int) -> Double {
        count > 0 ? Double(count) * NotchQuickAction.cellWidth + Double(count - 1) * NotchQuickAction.cellSpacing : 0
    }

    /// 编辑时整块(最左「+」、间距、`span` 格)的宽度,就是那排标记(`quickRowRects` 去掉外扩)的宽。
    public static func gridWidth(span: Int) -> Double {
        NotchQuickAction.cellWidth + NotchQuickAction.cellSpacing + cellsWidth(span)
    }

    /// 头部按几行留高度:编辑时两行,平时同 `usedRowCount`。
    public static func shownRowCount(_ slots: NotchQuickSlots, visibleSlots: Int, editing: Bool) -> Int {
        editing ? rowCount : slots.usedRowCount(visibleSlots: visibleSlots)
    }

    /// 按住之后指针挪到这里,还算不算长按。
    public static func holdStillCounts(from origin: CGPoint, to point: CGPoint) -> Bool {
        hypot(point.x - origin.x, point.y - origin.y) <= holdSlop
    }

    /// 同一下右键被派发两次(合成事件会这样)时,第二次离第一次不超过这么久,当成同一下。
    public static let repeatWindowSeconds: Double = 0.08

    /// 这一下按键是不是上一下的重复派发:右键一下进、再来一下就退,重复的那一下得认出来丢掉。
    public static func isRepeatedPress(previous: Double?, now: Double) -> Bool {
        guard let previous else { return false }
        return now >= previous && now - previous <= repeatWindowSeconds
    }

    /// 能不能进编辑 / 还能不能待在编辑里:窗口开着且看得见、开着快捷操作,那排画着:有曲目时在头部,没有曲目时在空闲卡片上
    /// (挂着「发现新播放器」提议时空闲卡片换成提议,没有那排)。有没有曲目一变那排就换了地方,由承载方另外退出编辑。
    public static func allowed(visible: Bool, surfaceVisible: Bool, hasTrack: Bool, showsQuickActions: Bool,
                               idlePromptShowing: Bool) -> Bool {
        visible && surfaceVisible && showsQuickActions && (hasTrack || !idlePromptShowing)
    }

    /// 编辑中指针不在卡片上、也不在「+」列表上,且没在拖:该开始倒数退出。
    public static func shouldCountDownLeave(editing: Bool, cardHovered: Bool, addPanelHovered: Bool, dragging: Bool) -> Bool {
        editing && !cardHovered && !addPanelHovered && !dragging
    }

    /// 编辑模式里一次鼠标键事件该怎么处理(窗口那层 `NotchLyricsWindow.sendEvent` 交给控制器的)。
    public enum PointerOutcome: Equatable, Sendable {
        /// 照常往下发。
        case pass
        /// 开始等长按(照常往下发,按钮该亮照亮)。
        case armHold
        /// 进编辑,这一下吞掉。
        case enter
        /// 退出编辑,这一下吞掉(连同它的松手)。
        case exit
    }

    public enum PointerButton: Sendable { case primary, secondary }

    /// 按下鼠标键时:没在编辑时,按在那排上右键(或 ⌃ 左键)进编辑、左键开始等长按;在编辑时,右键哪里都是退出,
    /// 左键按在那排(含「+」和 ×)以外是退出。`canEnter` 为假时(没有曲目、没开快捷操作)那排上的按键照常处理。
    public static func pointerDown(_ button: PointerButton, inRow: Bool, editing: Bool, canEnter: Bool) -> PointerOutcome {
        if editing {
            switch button {
            case .secondary: return .exit
            case .primary: return inRow ? .pass : .exit
            }
        }
        guard inRow, canEnter else { return .pass }
        return button == .secondary ? .enter : .armHold
    }

    /// 两行格子那一块里的一点落在哪一格:原点在这块左上角,这块宽是 `visibleSlots` 格(靠右、最右是第 0 格),上下两行。
    /// 落在这块左边(灰格那一侧)、上下出界都是 nil。格与格之间的缝归右边那一格。
    public static func slot(at point: CGPoint, visibleSlots: Int, rowSpacing: Double) -> (row: Int, slot: Int)? {
        let count = min(max(visibleSlots, 0), NotchQuickSlots.slotsPerRow)
        guard count > 0 else { return nil }
        let cell = NotchQuickAction.cellWidth, gap = NotchQuickAction.cellSpacing
        let width = cellsWidth(count)
        let height = Double(rowCount) * cell + Double(rowCount - 1) * rowSpacing
        let x = Double(point.x), y = Double(point.y)
        guard x >= 0, x <= width, y >= 0, y <= height else { return nil }
        let row = y < cell + rowSpacing / 2 ? 0 : 1
        let fromRight = width - x
        let slot = min(count - 1, Int(fromRight / (cell + gap)))
        return (row, slot)
    }

    /// 进入编辑的入口,只进日志。
    public enum Source: String, Sendable { case longPress = "long-press", rightClick = "right-click", debug }
    /// 退出编辑的原因,只进日志。
    public enum ExitReason: String, Sendable {
        case blankClick = "blank-click", rightClick = "right-click", pointerLeft = "pointer-left"
        case unavailable, debug
    }
}

extension NotchQuickEdit {
    /// 一格的地址:第几行、从最右数第几格。
    public struct Cell: Equatable, Sendable {
        public let row: Int
        public let slot: Int
        public init(row: Int, slot: Int) { self.row = row; self.slot = slot }

        /// `<格号>`(第一行)或 `<行>:<格号>`;行只有 0、1,格号在 `slotsPerRow` 以内。
        public init?(text: String) {
            let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            let row: Int?, slot: Int?
            switch parts.count {
            case 1: (row, slot) = (0, Int(parts[0]))
            case 2: (row, slot) = (Int(parts[0]), Int(parts[1]))
            default: return nil
            }
            guard let row, let slot, (0..<NotchQuickSlots.rowCount).contains(row),
                  (0..<NotchQuickSlots.slotsPerRow).contains(slot) else { return nil }
            self.init(row: row, slot: slot)
        }

        public var text: String { "\(row):\(slot)" }
    }

    /// `debug/notch-quick-edit` 的一条命令。
    public enum Command: Equatable, Sendable {
        case enter
        case exit
        case remove(Cell)
        case add(NotchQuickAction, Cell?)
        case move(Cell, to: Cell)
        case addPanel(open: Bool)
        /// 拖动中的样子(看得见的空格全画),同真拖动开始 / 结束走的入口。
        case dragPreview(on: Bool)

        /// 从查询参数读,一次只认一个动作;`slot` 只跟 `add`、`to` 只跟 `move` 一起带。
        public init?(query value: (String) -> String?) {
            let names = ["enter", "exit", "remove", "add", "move", "add-panel", "drag-preview"].filter { value($0) != nil }
            guard names.count == 1 else { return nil }
            if value("slot") != nil, names[0] != "add" { return nil }
            if value("to") != nil, names[0] != "move" { return nil }
            switch names[0] {
            case "enter", "exit":
                guard value(names[0]).flatMap(LyrimuseDeepLink.parseBool) == true else { return nil }
                self = names[0] == "enter" ? .enter : .exit
            case "remove":
                guard let cell = value("remove").flatMap(Cell.init(text:)) else { return nil }
                self = .remove(cell)
            case "add":
                guard let action = value("add").flatMap(NotchQuickAction.init(rawValue:)) else { return nil }
                if let raw = value("slot") {
                    guard let cell = Cell(text: raw) else { return nil }
                    self = .add(action, cell)
                } else {
                    self = .add(action, nil)
                }
            case "move":
                guard let from = value("move").flatMap(Cell.init(text:)),
                      let to = value("to").flatMap(Cell.init(text:)) else { return nil }
                self = .move(from, to: to)
            case "drag-preview":
                guard let on = value("drag-preview").flatMap(LyrimuseDeepLink.parseBool) else { return nil }
                self = .dragPreview(on: on)
            default:
                guard let open = value("add-panel").flatMap(LyrimuseDeepLink.parseBool) else { return nil }
                self = .addPanel(open: open)
            }
        }

        public var queryItems: [URLQueryItem] {
            switch self {
            case .enter: return [URLQueryItem(name: "enter", value: "1")]
            case .exit: return [URLQueryItem(name: "exit", value: "1")]
            case let .remove(cell): return [URLQueryItem(name: "remove", value: cell.text)]
            case let .add(action, cell):
                return [URLQueryItem(name: "add", value: action.rawValue)] + (cell.map { [URLQueryItem(name: "slot", value: $0.text)] } ?? [])
            case let .move(from, to): return [URLQueryItem(name: "move", value: from.text), URLQueryItem(name: "to", value: to.text)]
            case let .addPanel(open): return [URLQueryItem(name: "add-panel", value: open ? "1" : "0")]
            case let .dragPreview(on): return [URLQueryItem(name: "drag-preview", value: on ? "1" : "0")]
            }
        }
    }
}
