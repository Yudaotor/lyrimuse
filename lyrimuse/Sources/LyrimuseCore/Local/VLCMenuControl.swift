import ApplicationServices
import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// VLC 的随机 / 循环。脚本字典里没有,系统媒体遥控的随机 / 循环命令它也没订阅;通道是菜单栏「播放」里的三项:随机(开关)、
/// 单曲循环、全部循环(这两项互斥:按没勾的那项切过去、另一项自己清掉,按打勾的那项关掉)。勾跟着它的状态走,按下后 0.06 秒内跟上,
/// 写完不用防连点。菜单标题跟它的界面语言走,按快捷键认:全部循环是 ⌘L、紧跟着的 A→B 循环是 ⇧⌘L(都写死在它的界面文件里),
/// 往前一项是单曲循环、再往前一项是随机(随机的快捷键用户能改,不靠它)。它在后台、隐藏着照样读得到、按得动,不会被拉到前台。
///
/// 要「辅助功能」权限,但 VLC 不在需要这项权限的名单里(`needsAccessibilityPermission` 为 false,设置页、引导页、体检都不提它):
/// 已经授权就读得到、两颗键显示,没授权读出来是 nil、键不显示,不弹授权框。见 02 章决策 337。
public enum VLCMenuControl {
    public static let bundleID = PlaybackPlayer.vlc.bundleIdentifier
    public static let options: MusicPlaybackController.PlaybackModeOptions = [.shuffle, .repeatAll, .repeatOne]
    /// `AXMenuItemCmdModifiers` 里 ⇧ 那一位(⌘ 不记、默认就有)。
    public static let shiftModifier = 1

    public enum Repeat: Sendable, Equatable {
        case off, one, all
    }

    public struct State: Equatable, Sendable {
        public var shuffle: Bool
        public var repeating: Repeat

        public init(shuffle: Bool, repeating: Repeat) {
            self.shuffle = shuffle
            self.repeating = repeating
        }
    }

    /// 三项依次是随机、单曲循环、全部循环。
    public enum Item: Int, Sendable, Equatable {
        case shuffle = 0, repeatOne, repeatAll
    }

    /// 一个菜单里各项的快捷键(字符、修饰键)→ 随机那一项的下标:往后第二项是 ⌘L、第三项是 ⇧⌘L。没有或不止一处为 nil。
    /// 纯函数,selftest 覆盖。
    public static func shuffleIndex(keys: [(char: String?, modifiers: Int?)]) -> Int? {
        let hits = keys.indices.filter { i in
            i + 3 < keys.count && keys[i + 2].char == "L" && keys[i + 2].modifiers == 0
                && keys[i + 3].char == "L" && keys[i + 3].modifiers == shiftModifier
        }
        return hits.count == 1 ? hits[0] : nil
    }

    /// 三项的勾 → 状态;不是三项,或单曲循环、全部循环都打勾(它自己不会这样)为 nil。纯函数,selftest 覆盖。
    public static func state(marks: [String?]) -> State? {
        guard marks.count == 3 else { return nil }
        let on = marks.map { !($0 ?? "").isEmpty }
        guard !(on[1] && on[2]) else { return nil }
        return State(shuffle: on[0], repeating: on[1] ? .one : on[2] ? .all : .off)
    }

    /// 状态 → 档位。单曲循环压过随机(它的列表先看单曲循环,开着随机也一直重复这一首),其次随机、全部循环。纯函数,selftest 覆盖。
    public static func mode(_ s: State) -> MusicPlaybackController.MusicPlaybackMode {
        if s.repeating == .one { return .repeatOne }
        if s.shuffle { return .shuffle }
        return s.repeating == .all ? .repeatAll : .list
    }

    /// 切到某一档要按的项,按顺序按;已经是这一档为空。随机关掉单曲循环、全部循环不动;循环和不循环先关随机。纯函数,selftest 覆盖。
    public static func presses(for target: MusicPlaybackController.MusicPlaybackMode, from s: State) -> [Item] {
        var out: [Item] = []
        if s.shuffle != (target == .shuffle) { out.append(.shuffle) }
        switch target {
        case .shuffle:
            if s.repeating == .one { out.append(.repeatOne) }
        case .repeatAll:
            if s.repeating != .all { out.append(.repeatAll) }
        case .repeatOne:
            if s.repeating != .one { out.append(.repeatOne) }
        case .list:
            if s.repeating == .one { out.append(.repeatOne) }
            if s.repeating == .all { out.append(.repeatAll) }
        }
        return out
    }

    /// 交给引擎预解析的写法:单曲循环 `one`(压过随机)、随机 `shuffle`、全部循环 `all`、都没开 `off`。纯函数,selftest 覆盖。
    public static func queueRepeating(_ s: State) -> String {
        if s.repeating == .one { return "one" }
        if s.shuffle { return "shuffle" }
        return s.repeating == .all ? "all" : "off"
    }

    /// 当前状态;VLC 没在跑、没有辅助功能权限、找不到这三项时为 nil。会阻塞跨进程查询,别在主线程调。
    public static func readState() -> State? {
        items().flatMap { state(marks: $0.map { MenuBarAX.string($0, "AXMenuItemMarkChar") }) }
    }

    /// 当前档;读不到为 nil(同 `readState`)。会阻塞,别在主线程调。
    public static func readMode() -> MusicPlaybackController.MusicPlaybackMode? {
        readState().map(mode)
    }

    /// 切到某一档,返回该按的都按下去了没有(已经是这一档也算)。灰着的项(它开着模态询问框时)按不下去。会阻塞,别在主线程调。
    public static func setMode(_ target: MusicPlaybackController.MusicPlaybackMode) -> Bool {
        guard let items = items(), let current = state(marks: items.map { MenuBarAX.string($0, "AXMenuItemMarkChar") }) else {
            return false
        }
        var ok = true
        for item in presses(for: target, from: current) {
            ok = MenuBarAX.press(items[item.rawValue]) && ok
        }
        return ok
    }

    /// 「播放」菜单里随机、单曲循环、全部循环那三项。只对字符是 L 的项读修饰键,一整条菜单栏几百项不逐项读两次。
    private static func items() -> [AXUIElement]? {
        guard !SourceKnockout.isOut(.vlcMenu), let bar = MenuBarAX.menuBar(bundleID: bundleID) else { return nil }
        return items(in: bar).notingMenu(bundleID, .mode, in: bar)
    }

    private static func items(in bar: AXUIElement) -> [AXUIElement]? {
        for top in MenuBarAX.menuChildren(bar) {
            let entries = MenuBarAX.menuChildren(top)
            guard entries.count >= 4 else { continue }
            let keys = entries.map { item -> (char: String?, modifiers: Int?) in
                let char = MenuBarAX.string(item, kAXMenuItemCmdCharAttribute)
                return (char, char == "L" ? modifiers(item) : nil)
            }
            if let i = shuffleIndex(keys: keys) { return Array(entries[i...(i + 2)]) }
        }
        return nil
    }

    private static func modifiers(_ item: AXUIElement) -> Int? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(item, kAXMenuItemCmdModifiersAttribute as CFString, &value) == .success else { return nil }
        return (value as? NSNumber)?.intValue
    }
}

/// VLC 的播放列表,给引擎预解析(`PlayerQueryServer` 的 `vlc_queue`,引擎侧 `vlcqueue.go`)。脚本字典不给、不落盘,只在它主窗口里那张
/// 大纲表(`AXOutline`):列按标识符认(`name` 标题、`artist` 作者、`duration` 时长、用户打开了才有的 `album`),跟界面语言无关;
/// 主窗口隐藏、看不见的行照样读得到。没写标签的那一行标题是带扩展名的文件名、作者空,照认当前这首那一套拆「歌手 - 歌名」
/// (`PlayerOpenFile.fileNameIdentity`);有标签的行同样按真放到时那一套收多值、还原 GBK 乱码(`RepeatedTagValues`、
/// `PlayerTitleSplit.repairingCJKMojibake`);只用于视频的扩展名那一行歌手留空,引擎跳过。行里没有文件路径。
/// 换歌时它把当前这一项设成选中,选中的那一行交给引擎当提示(用户点了别的行就对不上,引擎按歌名歌手再找)。
/// 跨进程读一行约 1~2 毫秒、占它的主线程,最多读 `maxRows` 行、到 `readBudget` 为止。要辅助功能权限,没有为 nil,不弹框。见 02 章决策 337。
/// 侧栏选中「Podcast」时这张表列的是订阅的播客单集:表下方多出订阅 / 取消订阅那一条,条上的底图跟顶栏同一张(`podcastBarImage`),
/// 按它认(跟界面语言、控件编号都无关)。这时整张表不预取,选中的那一行给 `VLCPlayerInfo` 认播客单集。见 02 章决策 345。
public enum VLCPlaylist {
    public static let maxRows = 500
    public static let readBudget: TimeInterval = 4
    /// 顶栏和播客订阅条共用的底图,辅助功能描述是图片名。
    public static let podcastBarImage = "topbar background"
    /// 侧栏「播放列表」「媒体库」两行共用的图标;第一行带它的是播放列表。
    public static let playlistSidebarImage = "mv sidebar playlist"

    /// 表里一行的原文。
    public struct Row: Equatable, Sendable {
        public var title: String
        public var artist: String
        public var album: String
        public var duration: String

        public init(title: String, artist: String, album: String = "", duration: String) {
            self.title = title
            self.artist = artist
            self.album = album
            self.duration = duration
        }
    }

    /// 交给引擎的那份;`repeating` 见 `VLCMenuControl.queueRepeating`,读不出为 nil;`current` 是选中的那一行。
    public struct QueueReply: Codable, Equatable, Sendable {
        public var tracks: [PinePlaylist.Track]
        public var repeating: String?
        public var current: Int?

        public init(tracks: [PinePlaylist.Track], repeating: String?, current: Int?) {
            self.tracks = tracks
            self.repeating = repeating
            self.current = current
        }
    }

    /// 一行换成曲目。视频那一行歌手留空(引擎跳过):扩展名只用于视频的,或这次运行里认出过是视频的那一首(`rememberedVideo`,
    /// 键同 `MediaControlSnapshot.trackKey`,行里的歌手歌名原样拼)。纯函数,selftest 覆盖。
    public static func track(_ row: Row, rememberedVideo: Set<String> = []) -> PinePlaylist.Track {
        let seconds = PinePlaylist.duration(row.duration) ?? 0
        let ext = (VLCPlayerInfo.mediaExtension(of: row.title) ?? "").lowercased()
        if VLCPlayerInfo.videoExtensions.contains(ext)
            || rememberedVideo.contains(MediaControlSnapshot.trackKey(artist: row.artist, title: row.title)) {
            return PinePlaylist.Track(title: row.title, artist: "", album: "", duration: seconds, file: "")
        }
        guard row.artist.isEmpty else {
            let c = RepeatedTagValues.collapsing(artist: row.artist, title: row.title, album: row.album)
            let fixed = PlayerTitleSplit.repairingCJKMojibake([c.artist, c.title, c.album])
            return PinePlaylist.Track(title: fixed[1], artist: fixed[0], album: fixed[2], duration: seconds, file: "")
        }
        let id = PlayerOpenFile.fileNameIdentity(reportedArtist: "", reportedTitle: row.title, fileName: row.title,
                                                 duration: seconds > 0 ? seconds : nil)
        return PinePlaylist.Track(title: id?.title ?? PlayerTitleSplit.strippingAudioExtension(row.title), artist: id?.artist ?? "",
                                  album: row.album, duration: seconds, file: "")
    }

    /// 读列表、选中的那一行和菜单里的档;VLC 没在跑、没有辅助功能权限、找不到那张表时为 nil。表里是播客单集时一行都不交。
    /// 会阻塞跨进程查询,别在主线程调。
    public static func queueReply() -> QueueReply? {
        guard let table = readRows() else { return nil }
        guard !table.podcastView, table.playlistView else { return QueueReply(tracks: [], repeating: nil, current: nil) }
        let videos = VLCPlayerInfo.rememberedVideoKeys()
        return QueueReply(tracks: table.rows.map { track($0, rememberedVideo: videos) }, repeating: VLCMenuControl.readState().map(VLCMenuControl.queueRepeating),
                          current: table.selected)
    }

    /// 侧栏选中的是播放列表那一行:第一行带 `playlistSidebarImage` 的(媒体库那行图标一样、排在后面)。没选中、侧栏读不到
    /// 或没有那张图标时算是(表照旧当播放列表读)。纯函数,selftest 覆盖。见 02 章决策 347。
    public static func showsPlaylist(firstPlaylistRow: Int?, selected: Int?) -> Bool {
        guard let selected, let firstPlaylistRow else { return true }
        return selected == firstPlaylistRow
    }

    /// 这张表所在那一栏的直接子元素里,`podcastBarImage` 有两张(顶栏一张、播客订阅条一张)= 列的是播客单集。纯函数,selftest 覆盖。
    public static func showsPodcasts(siblingImageDescriptions: [String]) -> Bool {
        siblingImageDescriptions.filter { $0 == podcastBarImage }.count >= 2
    }

    /// 主窗口这张表此刻是不是播客单集、选中的那一行(只读这一行,不读整张表);读不到为 nil。会阻塞跨进程查询,别在主线程调。
    public static func podcastSelection() -> (podcastView: Bool, selected: Row?)? {
        guard let table = locate() else { return nil }
        guard table.podcastView else { return (false, nil) }
        let selected = MenuBarAX.children(table.outline, attribute: kAXSelectedRowsAttribute)
        return (true, selected.count == 1 ? row(selected[0], columns: table.columns) : nil)
    }

    /// 主窗口里列有 `duration` 的那张大纲表(左边侧栏也是大纲表,没有这一列)。
    static func readRows() -> (rows: [Row], selected: Int?, podcastView: Bool, playlistView: Bool)? {
        guard let table = locate() else { return nil }
        guard !table.podcastView, table.playlistView else { return ([], nil, table.podcastView, table.playlistView) }
        let deadline = Date().addingTimeInterval(readBudget)
        var rows: [Row] = []
        for element in MenuBarAX.children(table.outline, attribute: kAXRowsAttribute).prefix(maxRows) {
            guard Date() < deadline else { break }
            rows.append(row(element, columns: table.columns))
        }
        let selected = MenuBarAX.children(table.outline, attribute: kAXSelectedRowsAttribute)
        let current = selected.count == 1 ? (attribute(selected[0], kAXIndexAttribute) as? NSNumber)?.intValue : nil
        return (rows, current.flatMap { rows.indices.contains($0) ? $0 : nil }, table.podcastView, table.playlistView)
    }

    private static func locate() -> (outline: AXUIElement, columns: [String], podcastView: Bool, playlistView: Bool)? {
        guard !SourceKnockout.isOut(.vlcMenu), let app = MenuBarAX.application(bundleID: VLCMenuControl.bundleID) else { return nil }
        for window in MenuBarAX.children(app, attribute: kAXWindowsAttribute) {
            guard let outline = playlistOutline(in: window, depth: 0) else { continue }
            let columns = MenuBarAX.children(outline, attribute: kAXColumnsAttribute)
                .map { MenuBarAX.string($0, kAXIdentifierAttribute) ?? "" }
            guard columns.contains("name") else { return nil }
            let pane = MenuBarAX.element(outline, kAXParentAttribute).flatMap { MenuBarAX.element($0, kAXParentAttribute) }
            let images = pane.map { MenuBarAX.children($0).filter { MenuBarAX.string($0, kAXRoleAttribute) == kAXImageRole }
                .map { MenuBarAX.string($0, kAXDescriptionAttribute) ?? "" } } ?? []
            let sidebar = sidebarOutline(in: window, depth: 0)
            let playlistView = sidebar.map { showsPlaylist(firstPlaylistRow: firstPlaylistRow(in: $0), selected: selectedIndex(of: $0)) } ?? true
            return (outline, columns, showsPodcasts(siblingImageDescriptions: images), playlistView)
        }
        return nil
    }

    /// 侧栏:没有 `duration` 列的那张大纲表。
    private static func sidebarOutline(in element: AXUIElement, depth: Int) -> AXUIElement? {
        for child in MenuBarAX.children(element) {
            let role = MenuBarAX.string(child, kAXRoleAttribute)
            if role == kAXOutlineRole,
               !MenuBarAX.children(child, attribute: kAXColumnsAttribute).contains(where: {
                   MenuBarAX.string($0, kAXIdentifierAttribute) == "duration"
               }) {
                return child
            }
            if depth < 3, role == kAXSplitGroupRole || role == kAXScrollAreaRole || role == kAXGroupRole,
               let found = sidebarOutline(in: child, depth: depth + 1) {
                return found
            }
        }
        return nil
    }

    /// 侧栏里第一行带 `playlistSidebarImage` 的行号(行 → 格 → 图标),读到它就停。
    private static func firstPlaylistRow(in sidebar: AXUIElement) -> Int? {
        MenuBarAX.children(sidebar, attribute: kAXRowsAttribute).firstIndex { row in
            MenuBarAX.children(row).contains { cell in
                MenuBarAX.children(cell).contains {
                    MenuBarAX.string($0, kAXRoleAttribute) == kAXImageRole
                        && MenuBarAX.string($0, kAXDescriptionAttribute) == playlistSidebarImage
                }
            }
        }
    }

    private static func selectedIndex(of outline: AXUIElement) -> Int? {
        let selected = MenuBarAX.children(outline, attribute: kAXSelectedRowsAttribute)
        return selected.count == 1 ? (attribute(selected[0], kAXIndexAttribute) as? NSNumber)?.intValue : nil
    }

    private static func row(_ element: AXUIElement, columns: [String]) -> Row {
        let cells = MenuBarAX.children(element).map { MenuBarAX.string($0, kAXValueAttribute) ?? "" }
        let at = { (id: String) in columns.firstIndex(of: id).flatMap { cells.indices.contains($0) ? cells[$0] : nil } ?? "" }
        return Row(title: at("name"), artist: at("artist"), album: at("album"), duration: at("duration"))
    }

    private static func playlistOutline(in element: AXUIElement, depth: Int) -> AXUIElement? {
        for child in MenuBarAX.children(element) {
            let role = MenuBarAX.string(child, kAXRoleAttribute)
            if role == kAXOutlineRole,
               MenuBarAX.children(child, attribute: kAXColumnsAttribute).contains(where: {
                   MenuBarAX.string($0, kAXIdentifierAttribute) == "duration"
               }) {
                return child
            }
            if depth < 3, role == kAXSplitGroupRole || role == kAXScrollAreaRole || role == kAXGroupRole,
               let found = playlistOutline(in: child, depth: depth + 1) {
                return found
            }
        }
        return nil
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
}
