import Foundation
import LyrimuseCoreBase

/// 「歌词管理」侧栏的状态胶囊:一次只看一类,点一下只看这一类,再点一下回到「全部」。逐字 / 逐行 / 纯文本是「筛选」里的
/// 「歌词类型」,不在这里。
///
/// 「缺歌词」「纯音乐」跟设置页「歌词库」统计同一个成色阶梯(`LyricsKind.classify`):标了纯音乐的只算纯音乐,有纯文本兜底的
/// 不算缺歌词,胶囊上的数跟统计对得上。
public enum LyricsManagerStatus: String, CaseIterable, Sendable {
    case all
    /// 没有歌词:不是纯音乐,也没有纯文本兜底(含最近一轮一个歌词源都没应答的那些)。
    case missing
    case instrumental
    /// 手动调整过:改过歌词(`manual_lyrics`),或者调过时间轴偏移(`LyricsPinStore`)。
    case adjusted
    /// 低可信:自动选的、照常滚动显示的歌词只得了夹底的 1 分(`isLowConfidence`),方便逐首核对。见 11 章决策 191。
    case lowConfidence

    /// 引擎打分夹到的底分(`scoreLyricCandidateDetailed` 末尾「负分夹到 1」)。
    public static let lowConfidenceScore = 1

    /// 算不算低可信:分数是底分、带时间轴(逐字或逐行;另一段录音的 1 分冠军引擎只给纯文本,不在这里),没改过歌词,
    /// 也不是在搜索候选里手动采纳的(`hasManualPick` = 条目带 `manual_pick_sha`)。采纳不改 `lyrics_score`,分数还是
    /// 采纳前那份冠军的,不能拿来判采纳的这一份。见 11 章决策 192。用户点过「歌词正确」的(`isConfirmed` = 条目带
    /// `lyrics_confirmed_sha`)也不算;正文换了引擎就不再写这个字段,这里不用再比正文。
    public static func isLowConfidence(score: Int, kind: LyricsKind, isManual: Bool, hasManualPick: Bool, isConfirmed: Bool) -> Bool {
        score == lowConfidenceScore && (kind == .wordByWord || kind == .lineByLine) && !isManual && !hasManualPick && !isConfirmed
    }

    /// 一条记录在胶囊判定里用到的几样事实。
    public struct Facts: Sendable, Equatable {
        public let kind: LyricsKind
        public let isManual: Bool
        public let isPinned: Bool
        public let isLowConfidence: Bool

        public init(kind: LyricsKind, isManual: Bool, isPinned: Bool, isLowConfidence: Bool = false) {
            self.kind = kind
            self.isManual = isManual
            self.isPinned = isPinned
            self.isLowConfidence = isLowConfidence
        }
    }

    public func matches(_ facts: Facts) -> Bool {
        switch self {
        case .all: return true
        case .missing: return facts.kind == .none
        case .instrumental: return facts.kind == .instrumental
        case .adjusted: return facts.isManual || facts.isPinned
        case .lowConfidence: return facts.isLowConfidence
        }
    }

    /// 每个胶囊各有几首,一遍扫完。
    public static func counts(_ facts: [Facts]) -> [LyricsManagerStatus: Int] {
        var out = Dictionary(uniqueKeysWithValues: allCases.map { ($0, 0) })
        for item in facts {
            for status in allCases where status.matches(item) {
                out[status, default: 0] += 1
            }
        }
        return out
    }
}

/// 「歌词正确」跟引擎之间的约定(lyricsconfirm.go)。
public enum LyricsConfirmation {
    /// 缓存条目上的字段:用户认可的那份正文的指纹(算法同 `ManualPickLock.fingerprint`)。
    public static let entryKey = "lyrics_confirmed_sha"
    /// 用户看着的那份已经被换掉、引擎没记时的错误码:不是写入失败。
    public static let changedCode = "lyrics_changed"
}

/// 列表上面那一行写什么。在搜时写「找到 N 首」;「筛选」里选着东西时写「筛选结果」,不写成「全部歌曲」;只选了状态胶囊时写那
/// 一类的名字,胶囊本身已经亮着。
public enum LyricsManagerListHeading: Equatable, Sendable {
    case found, filtered, status, all

    public static func of(searching: Bool, popoverFilters: Bool, status: LyricsManagerStatus) -> Self {
        if searching { return .found }
        if popoverFilters { return .filtered }
        return status == .all ? .all : .status
    }
}

/// 「筛选」里「歌手」「专辑」那两张单选表的一项。
public struct LyricsManagerFacet: Hashable, Sendable {
    /// 归并键(繁简、大小写折过),筛选按它比。
    public let key: String
    public let title: String
    public let count: Int

    public init(key: String, title: String, count: Int) {
        self.key = key
        self.title = title
        self.count = count
    }

    /// 一遍数完每个归并键有几首,有展示名的列出来,按展示名排。
    public static func tally(_ keys: some Sequence<String>, titles: [String: String]) -> [LyricsManagerFacet] {
        var counts: [String: Int] = [:]
        for key in keys { counts[key, default: 0] += 1 }
        return counts.compactMap { key, count in titles[key].map { LyricsManagerFacet(key: key, title: $0, count: count) } }
            .sorted { ($0.title, $0.key) < ($1.title, $1.key) }
    }
}

/// 按专辑分组时组头和行里写什么。
public enum LyricsManagerAlbumGrouping {
    /// 组头的歌手:这一组里最多的那个写法,一样多取先出现的。一组只按主歌手归并,里面可能有合唱的几首,拿第一首的当组头的话
    /// 换个排序组头就变,别的行还都要各写一遍歌手。
    public static func headerArtist(_ artists: [String], key: (String) -> String) -> String {
        var counts: [String: Int] = [:]
        for artist in artists { counts[key(artist), default: 0] += 1 }
        let most = counts.values.max() ?? 0
        return artists.first { counts[key($0)] == most } ?? ""
    }

    /// 行里第二行:组头已经写了专辑和歌手,只写时长;歌手跟组头不一样(合作曲、合辑)时照样写歌手。时长也没有时写歌手,不留空行。
    public static func rowSubtitle(shownArtist: String, rowArtist: String, headerArtist: String, duration: String,
                                   key: (String) -> String) -> String {
        if key(rowArtist) == key(headerArtist) { return duration.isEmpty ? shownArtist : duration }
        return duration.isEmpty ? shownArtist : "\(shownArtist) · \(duration)"
    }
}

/// 「清理无效记录」挑哪些:不是歌、也找不回歌词的那些(广告、播客、有声书)。先要没有歌词(成色落在 `.none`)、没人工修正、
/// 没校准过时间轴,再满足两条之一:没有歌手(调用方传给人看的那个,播放器没报时用引擎认出来的);或者时长 ≥
/// `longDurationSecs`(见 11 章决策 83)。
public enum LyricsManagerCleanup {
    public static let longDurationSecs: Double = 20 * 60

    public static func isInvalid(artist: String, kind: LyricsKind, isManual: Bool, isPinned: Bool,
                                 durationSecs: Double) -> Bool {
        guard kind == .none, !isManual, !isPinned else { return false }
        if artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return durationSecs >= longDurationSecs
    }
}

/// 「歌词管理」侧栏的宽度:拖右边缘在 `minimum`～`maximum` 之间调,双击拖柄回到 `standard`。窗口窄到右边留不出
/// `detailMinimum` 时侧栏跟着让,但不小于 `minimum`;存下来的值不因此改动,窗口拉宽了就回到原来的宽度。
public enum LyricsManagerSidebarWidth {
    public static let minimum = 440.0
    public static let maximum = 640.0
    public static let standard = 540.0
    /// 右边详情至少留这么宽。
    public static let detailMinimum = 480.0

    /// 拖动中、存盘前夹进范围;不是有限数时回到 `standard`。
    public static func clamped(_ width: Double) -> Double {
        guard width.isFinite else { return standard }
        return min(max(width, minimum), maximum)
    }

    /// 存下来的宽度在这扇窗口里实际画多宽。`inset` 是侧栏左边离窗口边缘的距离。
    public static func shown(stored: Double, windowWidth: Double, inset: Double) -> Double {
        let room = windowWidth - inset - detailMinimum
        return max(minimum, min(clamped(stored), room))
    }
}

/// 「同曲条目」面板左边那列条目的宽度:右缘拖柄拖、松手记下,双击回到 `standard`;面板窄时右边的对照至少留 `detailMinimum`。
public enum SongVersionsListWidth {
    public static let minimum = 240.0
    public static let maximum = 600.0
    public static let standard = 320.0
    public static let detailMinimum = 440.0

    /// 拖动中、存盘前夹进范围;不是有限数时回到 `standard`。
    public static func clamped(_ width: Double) -> Double {
        guard width.isFinite else { return standard }
        return min(max(width, minimum), maximum)
    }

    /// 存下来的宽度在这么宽的面板里实际画多宽。
    public static func shown(stored: Double, panelWidth: Double) -> Double {
        max(minimum, min(clamped(stored), panelWidth - detailMinimum))
    }
}
