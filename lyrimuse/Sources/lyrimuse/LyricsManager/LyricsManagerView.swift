import SwiftUI
import Combine
import LyrimuseCore
import os

private let editLog = Logger(subsystem: "me.yudaotor.lyrimuse", category: "lyrics-manager")

/// 只转发 appLanguage 的窄代理(性能审计,照 OverlayPlayback/NotchPlayback 的
/// 既有模式):歌词管理窗口/搜索弹窗订阅 AppSettings 的唯一目的就是「手动切换语言时重新
/// 渲染」,而 @ObservedObject 整对象订阅会让 AppSettings 47 个 @Published 里任何一个变化
/// (设置页拖字号滑杆、拖色轮……)都触发这两个视图整个 body 重算 —— 歌词管理的 body 含
/// 全量筛选,设置窗同开时拖一下滑杆就是逐帧的全表重算。
@MainActor
final class AppLanguageObserver: ObservableObject {
    static let shared = AppLanguageObserver()
    @Published private(set) var appLanguage = ""
    private var sub: AnyCancellable?
    private init() {
        // sink 用参数值,不回读源属性(@Published willSet 时机,回读是旧值)。
        sub = AppSettings.shared.$appLanguage.removeDuplicates()
            .sink { [weak self] in self?.appLanguage = $0 }
    }
}

/// 只转发"当前播放的是哪首歌"的窄代理,同上面 AppLanguageObserver 一个套路。
///
/// 让高亮跟着"窗口开着期间换歌"实时更新,不止在开窗那一刻和点「定位」时定位一次。这个窗口特意**不**整对象订阅
/// `PlaybackCoordinator`:那个单例还同时发布 currentLine/anchor,播放中每秒 20 次刷新,订阅整对象会
/// 把这个窗口的 body 拖进 20Hz 重渲染,所以要单独开一条窄管道,只转发 artist/title/album
/// 这三个"换歌才变一次"的属性,合成一个去重后的签名串,给 `.onChange` 当触发信号用——
/// 真正的 key 匹配逻辑仍然读 `PlaybackCoordinator.shared` 的快照(见 focusCurrentlyPlaying),
/// 这里只负责"该不该再跑一次"。封面换歌之后晚一拍才到,单独转发给「正在播放」那一行。
@MainActor
final class LyricsManagerNowPlayingObserver: ObservableObject {
    @Published private(set) var trackSignature = ""
    @Published private(set) var artwork: NSImage?
    @Published private(set) var displayArtist = ""
    /// 歌词引擎常驻进程一直不在:占位行不再说「搜索歌词中…」,改说「歌词引擎未运行」(15 章决策 115)。
    @Published private(set) var engineNotRunning = false
    /// 播放器标成不可用的指令。变了就重算预览里能不能点句子跳转(`acceptsSeek` 自己不发布)。
    @Published private(set) var blockedCommands: Set<PlayerCommand> = []
    private var sub: AnyCancellable?
    private var artworkSub: AnyCancellable?
    private var displayArtistSub: AnyCancellable?
    private var engineSub: AnyCancellable?
    private var commandsSub: AnyCancellable?
    init() {
        let p = PlaybackCoordinator.shared
        commandsSub = p.$blockedCommands.removeDuplicates().sink { [weak self] in self?.blockedCommands = $0 }
        sub = Publishers.CombineLatest3(p.$artist, p.$title, p.$album)
            .map { artist, title, album in "\(artist)|\(title)|\(album)" }
            .removeDuplicates()
            .sink { [weak self] in self?.trackSignature = $0 }
        // 「正在播放」那一行显示的歌手:带署名纠正和引擎认出来的歌手兜底,认出来比换歌晚一拍,单独转发。
        displayArtistSub = p.$displayArtist
            .removeDuplicates()
            .sink { [weak self] in self?.displayArtist = $0 }
        artworkSub = p.$artworkImage
            .removeDuplicates { $0 === $1 }
            .sink { [weak self] in self?.artwork = $0 }
        engineSub = p.$engineNotRunning
            .removeDuplicates()
            .sink { [weak self] in self?.engineNotRunning = $0 }
    }
}

// 歌词来源筛选。"无来源"对应老缓存(lyrics_source 字段是后来才加的,更早解析的
// 条目永久没有这个值,除非重新解析)。
//
// 必须从 LyricsSource.allCases 派生,不能手写字面量清单——手写清单会在加新源时
// 静默漏掉它,按来源筛选永远筛不到。
//
// 派生的理由:那个枚举已经是全项目
// "歌词源有哪些"的唯一真源(设置页勾选框、顺序优先排序、搜索弹窗徽章都读它),
// 派生之后以后加源这里自动跟上,不存在"忘了补"这种可能。顺序也跟着枚举走 —— 那个顺序
// 本身有语义(按实测采用率排),两处保持一致比各排各的好。
// 守卫见引擎侧 lyricsourceregistry_test.go 的 TestSwiftSourceFilterDerivesFromEnum。
private enum SourceFilter: Hashable, Identifiable {
    case all
    case named(String)
    case none

    static let all_: [SourceFilter] = [.all] + LyricsSource.allCases.map { .named($0.rawValue) } + [.none]

    /// 下拉实际列的:内置源之外,再补上条目里出现过的播放器自带来源(KKBOX、Spotify 的本地歌词,
    /// 见 EnrichCacheStore.extraSources),排在「无来源」前面。
    static func options(extraSources: [String]) -> [SourceFilter] {
        var out = all_
        out.insert(contentsOf: extraSources.map { .named($0) }, at: out.count - 1)
        return out
    }

    /// 按原始来源名区分:显示名会重名(几个已删除的自定义来源、跟内置源同名的自定义来源)。
    var id: String {
        switch self {
        case .all: return "all"
        case .none: return "none"
        case .named(let s): return "named:" + s
        }
    }
    var label: String {
        switch self {
        case .all: return L10n.t("全部来源")
        case .none: return L10n.t("无来源")
        case .named(let s): return sourceDisplayName(s) // 展示用中文名,matches(_:) 仍按原始的 s 比较
        }
    }

    func matches(_ source: String) -> Bool {
        switch self {
        case .all: return true
        case .none: return source.isEmpty
        case .named(let s): return source == s
        }
    }
}

// 「筛选」里的「歌词类型」:逐字 / 逐行 / 纯文本,跟设置页「歌词库」统计同一个成色阶梯(LyricsKind)。没词和纯音乐那两档
// 是外面的「缺歌词」「纯音乐」胶囊,不在这里重复(见 11 章决策 77、80)。
private enum KindFilter: Hashable {
    case all
    case only(LyricsKind)

    static let choices: [LyricsKind] = [.wordByWord, .lineByLine, .plainText]

    var id: String {
        switch self {
        case .all: return "all"
        case let .only(kind): return kind.rawValue
        }
    }
}

/// 排序方式。没选过时是「更新时间 新→旧」;在搜时这一档改按相关度排(见 11 章决策 87)。
///
/// 「更新时间」两档补上。上面那版注释曾写着"没有这个候选,
/// 缓存里没有任何时间戳字段"——**结论对、理由不全**:缓存里确实没有一个表达"更新时间"的
/// 字段(实测覆盖率 decided_at 73% / translation_ts 25% / peripheral_ts 9% /
/// lyrics_rescore_ts 7%,全是偏科的局部时间戳,而 decided_at 还只反映"自动决策",手改
/// 歌词根本不动它),但**不需要扩缓存格式** —— 导出的歌词文件 mtime 就是这个信号,而且
/// 覆盖率 3169/3210。见 `Summary.lyricsUpdatedAt` 的头注(含"为什么它不会被引擎
/// 每次启动重写冲掉"这个关键前提)。
private enum LyricsSortOption: String, CaseIterable, Identifiable {
    case titleAscending, titleDescending
    case artistAscending, artistDescending
    case albumAscending, albumDescending
    case sourceAscending, sourceDescending
    case updatedDescending, updatedAscending
    // 证据薄的排最前 —— 「当初只有两三个源应答就定了案」的那批,
    // 用户没法从任何别的列看出来。只给升序一档:降序("证据最厚的排最前")没有对应的
    // 用途,而每加一档下拉就长一行。
    case evidenceAscending

    var id: String { rawValue }

    /// 菜单里的名字。存进偏好(`np:lyricsManagerSortOption`)的是 rawValue,别拿文案当 rawValue:改一次文案,存下的排序
    /// 就认不出来、悄悄回到默认(见 11 章决策 92)。
    var title: String {
        switch self {
        case .titleAscending: return L10n.t("歌名 A→Z")
        case .titleDescending: return L10n.t("歌名 Z→A")
        case .artistAscending: return L10n.t("歌手 A→Z")
        case .artistDescending: return L10n.t("歌手 Z→A")
        case .albumAscending: return L10n.t("专辑 A→Z")
        case .albumDescending: return L10n.t("专辑 Z→A")
        case .sourceAscending: return L10n.t("来源 A→Z")
        case .sourceDescending: return L10n.t("来源 Z→A")
        case .updatedDescending: return L10n.t("更新时间 新→旧")
        case .updatedAscending: return L10n.t("更新时间 旧→新")
        case .evidenceAscending: return L10n.t("应答源最少")
        }
    }

    /// 翻译成 LyrimuseCore 里那套纯规则。**规则本身**(哪一档优先、平局怎么断、缺失值
    /// 排在哪儿)住在 `LyricsSortOrder`,不在这里 —— 那边 lyrimuse-selftest 够得到,
    /// 能逐档钉住;留在这个 private enum 里的话一行覆盖都没有(搬走的缘由见它的头注)。
    var coreOrder: LyricsSortOrder {
        switch self {
        case .titleAscending: return .title(ascending: true)
        case .titleDescending: return .title(ascending: false)
        case .artistAscending: return .artist(ascending: true)
        case .artistDescending: return .artist(ascending: false)
        case .albumAscending: return .album(ascending: true)
        case .albumDescending: return .album(ascending: false)
        case .sourceAscending: return .source(ascending: true)
        case .sourceDescending: return .source(ascending: false)
        case .updatedAscending: return .updated(ascending: true)
        case .updatedDescending: return .updated(ascending: false)
        case .evidenceAscending: return .evidence(ascending: true)
        }
    }

    /// 按这个选项给一份已经筛选完的列表排序。
    ///
    /// 排序键**一次性算好再排**,不在比较器里现算。来源展示名要查本地化表(一次约 7µs),按来源记住、每种只查一次,
    /// 别逐行查:三万行时光这一步就要两三百毫秒,窗口重新露出来、列表换新的时候在主线程上。排的是下标,不是
    /// (排序键, 摘要) 元组:归并时要反复搬元素,搬一次排序键就要 retain / release 好几个字符串。见 11 章决策 165。
    func sorted(_ items: [EnrichCacheStore.Summary]) -> [EnrichCacheStore.Summary] {
        let order = coreOrder
        var sourceNames: [String: String] = [:]
        let keys = items.map { s -> LyricsSortKey in
            let name: String
            if let known = sourceNames[s.lyricsSource] {
                name = known
            } else {
                name = sourceDisplayName(s.lyricsSource)
                sourceNames[s.lyricsSource] = name
            }
            return s.lyricsSortKey(sourceDisplayName: name)
        }
        return keys.indices.sorted { order.less(keys[$0], keys[$1]) }.map { items[$0] }
    }
}

extension EnrichCacheStore.Summary {
    /// 搜索框的谓词(`q` 已转小写)。歌手两个写法都认:用户可能按原始写法搜(播放器里看到的那个),也可能按官方名搜。
    /// 专辑名一起搜:「筛选」里的专辑是「选一个精确专辑名」,搜索框是「打几个字模糊找」,两者互补。
    func matchesSearch(_ q: String) -> Bool {
        searchArtistLower.contains(q) || searchDisplayArtistLower.contains(q) || searchTitleLower.contains(q)
            || searchAlbumLower.contains(q)
    }

    /// 映射成排序用的纯值类型。歌手/专辑取的是归一化键(`normPrimaryArtist`/`normAlbum`,
    /// 折过简体+小写)而不是列表里展示的原始写法——理由见 `Summary.displayArtist` 的注释:"筛选/排序继续按统一名归并不变,只是这一列如实展示每条记录
    /// 自己的原始歌手名"。同一位歌手因为原始标签写法不同(简繁/大小写)被拆成两条记录时,
    /// 按归一化键排还能让它们挨在一起;按展示字符串排就会被拆到列表两端。
    /// - Parameter name: 这条来源的展示名(`sourceDisplayName(lyricsSource)`),调用方按来源记住了传进来。
    func lyricsSortKey(sourceDisplayName name: String) -> LyricsSortKey {
        LyricsSortKey(
            normPrimaryArtist: normPrimaryArtist,
            normAlbum: normAlbum,
            title: title,
            searchTitleLower: searchTitleLower,
            sourceDisplayName: name,
            hasSource: !lyricsSource.isEmpty,
            lyricsUpdatedAt: lyricsUpdatedAt,
            resolvedAt: resolvedAt,
            sourcesRespondedCount: sourcesRespondedCount
        )
    }
}

// 歌手筛选下拉按"主歌手"合并——同一位歌手的合唱曲目(如"宇多田ヒカル & Skrillex")
// 不应该在下拉里单独占一行,应该并进"宇多田ヒカル"那一项里;选中某位歌手后,连同他/她
// 参与的合唱曲目也一起展示出来,不是只看完全同名的条目。分隔符跟 lyrimuse-engine/match.go 的
// artistCreditParts 用同一套(/、&,，×),取分割后的第一段作为归并键,大小写/首尾空白
// 不影响判定,但下拉里展示、真正拿去比较分组的是原始未分割的 artist 全文里截出来的
// 第一段(保留原始大小写/写法,不额外转小写)。
func primaryArtist(_ full: String) -> String {
    let seps = CharacterSet(charactersIn: "/、&,，×")
    let first = full.components(separatedBy: seps).first ?? full
    return first.trimmingCharacters(in: .whitespaces)
}

// 繁体折成简体,只用来算"是不是同一个人/同一张专辑"的归并键,不改动任何展示文案——
// 跟引擎那边 match.go/t2s.go 的 toSimplified 是同一个目的,但这边是 Swift 代码,
// 按 ICU 的繁转简规则做(`HanScriptTransform`)(例如:"100種生活"/"100种生活" 这类
// 繁简差一个字的专辑名,之前的归并键只转小写、不管繁简,被当成两张不同专辑,在筛选下拉
// 里重复出现)。ICU 不管异体字(「張震嶽」只转成「张震嶽」,「妳」原样留着),转完再过 `HanVariants` 异体字表,
// 见 08 章决策 68。
//
// 按原串 memoize:转一次是微秒级,而
// 排序/筛选/归并把它放进了 O(N)~O(N·logN) 路径;歌手/专辑名的重复率极高(几百条数据
// 只有几十个不同值),备忘之后全库只为每个**不同**字符串付一次。缓存无界但输入面就是
// 缓存里的歌手/专辑/筛选值,量级几百条、常驻几十 KB,可接受。
// NSLock + nonisolated(unsafe):主线程(筛选)和 EnrichCacheStore.buildSummaries 的
// 后台构建线程都会调,照 PlayCountFold.key 的同款 memo 模式。
private let toSimplifiedCacheLock = NSLock()
nonisolated(unsafe) private var toSimplifiedCache: [String: String] = [:]

func toSimplified(_ s: String) -> String {
    toSimplifiedCacheLock.lock()
    let hit = toSimplifiedCache[s]
    toSimplifiedCacheLock.unlock()
    if let hit { return hit }
    let result = HanVariants.normalizeToSimplified(HanScriptTransform.toSimplified(s))
    toSimplifiedCacheLock.lock()
    toSimplifiedCache[s] = result
    toSimplifiedCacheLock.unlock()
    return result
}

// 每个歌词源一个固定色,列表 / 详情页 / 搜索候选 / 设置页「歌词来源」共用。底色表和「深浅外观下都看得清」的规则在
// Core `LyricsSourceTint`。认不出的来源(没有来源、自定义来源)用中性灰。
func sourceColor(_ source: String) -> Color { sourceColors[source] ?? .secondary }

private let sourceColors: [String: Color] = LyricsSourceTint.bases.keys.reduce(into: [:]) { out, source in
    out[source] = LyricsSourceTint.color(source).map { Color(nsColor: $0) }
}

// 歌词来源展示名——网易云音乐/QQ音乐/酷狗音乐是国内用户认得出的中文写法;LRCLIB 这类
// 西方的歌词库(品牌)没有约定俗成的中文名,保留英文原名,不强行硬翻一个不存在的中文名。
/// 「在汽水音乐中播放时用汽水音乐的歌词（晚 2.3 秒）」:偏移是那份相对现在这份主歌词的。歌词管理详情页和搜索面板共用。
func playerLyricsVersionText(bundleID: String, source: String, shiftMs: Int) -> String {
    let player = SongVersionsSheet.playerDisplayName(bundleID)
    let secs = String(format: "%.1f", Double(abs(shiftMs)) / 1000)
    let format = shiftMs >= 0 ? L10n.t("在%1$@中播放时用%2$@的歌词（晚 %3$@ 秒）")
        : L10n.t("在%1$@中播放时用%2$@的歌词（早 %3$@ 秒）")
    return String(format: format, player, sourceDisplayName(source), secs)
}

func sourceDisplayName(_ source: String) -> String {
    switch source {
    case "netease": return L10n.t("网易云音乐")
    case "qq": return L10n.t("QQ 音乐")
    case "kugou": return L10n.t("酷狗音乐")
    case "lrclib": return "LRCLIB"
    // amll-ttml-db 是社区维护的 TTML 歌词库(github.com/amll-dev/amll-ttml-db),
    // 跟 LRCLIB 一样是没有中文名的项目名,保留原名。
    case "amll": return "AMLL"
    // LyricFind——国际品牌名,没有约定俗成的中文译名,同上保留原名。
    // 检索机制上走的是 YouTube Music,但候选过滤只留真正的 LyricFind 数据(见
    // lyrimuse-engine/ytmusic.go 头注),所以展示名如实叫 LyricFind、不叫 YouTube Music。
    case "lyricfind": return "LyricFind"
    // 酷我音乐——国内用户认得出的中文写法,同网易云/QQ/酷狗。
    case "kuwo": return L10n.t("酷我音乐")
    // 咪咕音乐——同酷我,用国内用户认得出的中文写法。
    case "migu": return L10n.t("咪咕音乐")
    // Deezer——国际品牌名,没有约定俗成的中文译名,同 LyricFind
    // 保留原名。它跟 lyricfind 数据同源(都是 LyricFind 供词),但**展示成两个源**是对的:
    // 用户看到的是"哪条管道给出了这份候选",两条管道的接口与可用性都不一样(实测这台机器上
    // lyricfind 整源不可用、deezer 正常出词),见 lyrimuse-engine/deezer.go。
    case "deezer": return "Deezer"
    // Apple Music——官方中文名就是「Apple Music」,Apple 自己在简中界面里
    // 也不译,保留原名。它是全部源里唯一给**官方逐字**时间轴的一家(见 lyrimuse-engine/applemusic.go)。
    case "applemusic": return "Apple Music"
    // 汽水音乐——官方中文名,跟网易云/QQ/酷狗同一档写法。
    case "soda": return L10n.t("汽水音乐")
    // VIBE——Naver 的音乐服务,品牌名,中文界面里也写 VIBE,保留原名。
    case "vibe": return "VIBE"
    // Genie——韩国 KT 旗下的音乐服务(지니뮤직),品牌名,保留原名。
    case "genie": return "Genie"
    // PetitLyrics——日本 SyncPower 的同步歌词服务(日文名プチリリ),品牌名,保留英文原名。
    case "petitlyrics": return "PetitLyrics"
    // Zing MP3——越南 VNG 旗下的音乐服务,品牌名,保留原名。
    case "zing": return "Zing MP3"
    // Megalobiz——用户上传同步歌词的网站,品牌名,保留原名。
    case "megalobiz": return "Megalobiz"
    case "betterlyrics": return "Better Lyrics"
    // Unison——社区歌词库的名字,保留原名。
    case "unison": return "Unison"
    // KKBOX 本地歌词——品牌名,中文界面里也写 KKBOX,保留原名。不在 LyricsSource 里(设置里没有它的开关),
    // 只在这份词确实来自 KKBOX 时显示出来。
    case "kkbox": return "KKBOX"
    // Spotify 本地歌词——品牌名,保留原名。同 KKBOX,不在 LyricsSource 里,只在这份词确实来自 Spotify 缓存时显示。
    case "spotify": return "Spotify"
    // Amazon Music 本地歌词——品牌名,保留原名。同 KKBOX,不在 LyricsSource 里,只在这份词确实来自它时显示。
    case "amazon": return "Amazon Music"
    // 本地歌词文件——同 KKBOX,不在 LyricsSource 里,只在这份词确实来自正在放的文件同名的 .lrc 时显示。
    case "localfile": return L10n.t("本地歌词文件")
    // 洛雪本地歌词——同 KKBOX,不在 LyricsSource 里,只在这份词确实来自洛雪存下的那份时显示。
    case "lxmusic": return L10n.t("洛雪音乐")
    // Any Listen 本地歌词——品牌名,各语言都写 Any Listen。同 KKBOX,只在这份词确实来自它存下的那份时显示。
    case "anylisten": return "Any Listen"
    // Aeri(旧名 ytm-rs)本地歌词——应用名,跟装着的版本走。同 KKBOX,只在这份词确实来自它存下的那份时显示。
    case "ytmrs": return YtmRsEdition.displayName
    // 街声本地歌词——复用播放器名那条键。同 KKBOX,只在这份词确实来自它的歌曲缓存库时显示。
    case "streetvoice": return L10n.t("街声")
    // 用户在「搜索候选歌词」里导入的文件。
    case "import": return L10n.t("导入的文件")
    case "": return L10n.t("无来源")
    default:
        // 自定义来源(plugin:<id>)显示插件自己的名字,已删掉的显示「已删除的自定义来源」;见 14 章「自定义歌词来源」。
        return LyricPluginSource.displayName(source, names: LyricPluginNameTable.shared.names,
                                             deletedLabel: L10n.t("已删除的自定义来源")) ?? source
    }
}

/// 来源名后面要不要跟「自定义」小标。
func sourceIsCustom(_ source: String) -> Bool { LyricPluginSource.isPlugin(source) }

// 「歌词管理」列表里来源徽章的悬停提示。绝大多数来源就是展示名本身;设置页「歌词来源」那一格悬停说的是
// `LyricsSource.about`,不走这里。
//
// lyricfind 是唯一一个"展示名 ≠ 检索对象"的源:数据是 LyricFind 的(候选过滤只留真正的
// LyricFind 数据,见 lyrimuse-engine/ytmusic.go 头注),但取数走的是 YouTube Music 这条管道。
// 界面上这两个名字此前是分开出现的——平时的展示名按**数据来源**叫 LyricFind,出事时的失败
// 文案按**管道**叫 "YouTube Music 在这个网络所在地区不可用"(LyricSourceFailureReason.swift)——
// 这个分工本身是对的(平时关心拿到谁的词,出事关心该动哪条链路),但两个名字之间的关系
// 在界面上无处可看。接完 Deezer(同样是 LyricFind 供词的另一条管道)之后用户
// 直接问到"这里该写 LyricFind 还是 YouTube Music",说明这层关系确实需要在界面上讲一句,
// 就借这个本来空着的槽位讲。展示名不动:改叫 YouTube Music 会 over-promise——实测 YTM
// 命中的候选里 6/9 是别家转发、全部被闸门拒掉,不是"YouTube Music 有的都能拿到"。
func sourceHelpText(_ source: String) -> String {
    switch source {
    case "lyricfind": return L10n.t("LyricFind（经由 YouTube Music 检索）")
    case _ where LyricPluginSource.isPlugin(source):
        return String(format: L10n.t("由你添加的脚本「%@」提供"), sourceDisplayName(source))
    default: return sourceDisplayName(source)
    }
}

// 窗口位置/尺寸/所在屏幕的持久化(补——「歌词窗口」修过同一类
// 问题,这扇姐妹窗口当时漏补)。这扇窗完全靠 SwiftUI `Window(id:)` 的系统状态恢复,而
// 系统那套的问题不在"存不存",在**它不认识屏幕**:多显示器下拔插一次或换个分辨率,
// 窗口经常回到主屏、或者落在一块已经不存在的屏幕的坐标上,表现为表格标题列被从左边
// 硬切、各行掉的字符数不一样、没有省略号。
//
// 不复制 LyricsWindowView.swift 里 LyricsWindowController 整个类——那个还带置顶/
// 伪全屏/红绿灯重定位,跟这扇窗口无关;这里只抽最小的一份:存 frame(绝对屏幕坐标)+
// 所在屏幕的稳定 ID,恢复时先认屏幕,那块屏没了就整个放弃、交回系统默认,绝不拿旧坐标
// 往现有屏幕上硬摆;认得出屏幕但分辨率/缩放变了就把 frame 夹进它当前的可见区。
// 两把 key 用独立命名空间,不跟歌词窗口那两把混。
@MainActor
private final class LyricsManagerWindowFramePersistence: ObservableObject {
    private static let frameKey = "np:lyricsManagerWindowFrame"
    private static let screenKey = "np:lyricsManagerWindowScreenID"

    private weak var window: NSWindow?
    private var frameObserver: NSObjectProtocol?
    private var resizeObserver: NSObjectProtocol?
    private var closeObserver: NSObjectProtocol?
    private var keyObservers: [NSObjectProtocol] = []
    private var firstResponderObservation: NSKeyValueObservation?
    private var persistFrameTask: Task<Void, Never>?
    /// 记的那块屏不在了,窗口在别的屏上借住:这期间不写盘,那块屏回来就送回去。规则同歌词窗口(07 章决策 145)。
    private var isBorrowingScreen = false
    /// 用户亲手挪过、拉过窗口(willMove,或 didMove / didResize 时鼠标左键按着):下一次落盘照写,借屏作罢。
    private var userRepositioned = false
    private var willMoveObserver: NSObjectProtocol?
    private var screenParametersObserver: NSObjectProtocol?

    /// 列表此刻有没有键盘焦点:窗口是主窗口,第一响应者是那张表格。这时选中行铺实心强调色,行里彩色的字要换成白字那一套。
    /// `.inset` 样式的列表里 backgroundProminence 不跟着变,所以看 AppKit 自己的状态。
    @Published private(set) var listHasKeyFocus = false

    /// 首次(以及每次 SwiftUI 重新求值 NSViewRepresentable 时)调用,只在真的换了一个
    /// 窗口实例时才重新挂观察者——同一扇窗口重复 attach 是空操作。
    func attach(_ window: NSWindow) {
        guard self.window !== window else { return }
        self.window = window
        isBorrowingScreen = false
        userRepositioned = false
        // 先恢复再挂观察者:顺序反过来的话,恢复这一次 setFrame 会立刻触发 didMove/
        // didResize、把刚读出来的值原样再写一遍(无害但没意义),更糟的是恢复失败
        // (屏幕不在了)时会把系统摆的那个默认位置当成用户意图存下来。
        restorePersistedFrame(window)
        // 手动挂进「Window」菜单(= Dock 图标右键菜单里的窗口列表)——理由见姐妹窗口
        // LyricsWindowView.swift 的 LyricsWindowController.addToWindowsMenu 那段注释:
        // AppKit 自动的"Window"菜单填充在这三扇窗(歌词管理/设置/歌词窗口)身上都不可信
        // (它们最小化后 AXSubrole 都是 AXDialog),所以三扇窗统一手动登记,不区分谁真的需要。
        window.isExcludedFromWindowsMenu = false
        NSApp.addWindowsItem(window, title: window.title, filename: false)
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { note in
            if let win = note.object as? NSWindow { NSApp.removeWindowsItem(win) }
        }
        if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) }
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
        // didMove 和 didResize 合用一个回调:两者要存的东西完全一样,而拖动窗口边角同时
        // 产生这两个通知,分开挂只会写两遍。
        let persist: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                if NSEvent.pressedMouseButtons & 1 != 0 { self?.userRepositioned = true }
                self?.schedulePersistFrame()
            }
        }
        frameObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: window, queue: .main, using: persist)
        resizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: window, queue: .main, using: persist)
        if let willMoveObserver { NotificationCenter.default.removeObserver(willMoveObserver) }
        willMoveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willMoveNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.userRepositioned = true }
        }
        if screenParametersObserver == nil {
            screenParametersObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let window = self.window, window.isVisible else { return }
                    self.reconcileScreens(window)
                }
            }
        }
        observeListFocus(window)
    }

    private func observeListFocus(_ window: NSWindow) {
        keyObservers.forEach(NotificationCenter.default.removeObserver)
        let refresh: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleListFocusRefresh() }
        }
        keyObservers = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: window, queue: .main, using: refresh)
        }
        // firstResponder 支持 KVO(NSWindow.h)。
        firstResponderObservation = window.observe(\.firstResponder) { [weak self] _, _ in
            DispatchQueue.main.async { self?.scheduleListFocusRefresh() }
        }
        scheduleListFocusRefresh()
    }

    /// 推到下一拍再发布:第一响应者可能在 SwiftUI 更新视图的当中换,不能在那时改 @Published。
    private func scheduleListFocusRefresh() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            let focused = window.isKeyWindow && window.firstResponder is NSTableView
            if focused != self.listHasKeyFocus { self.listHasKeyFocus = focused }
        }
    }

    /// 等窗口成为主窗口、列表的表格装上至少 `minRows` 行,最多等 `timeout` 秒,到点照样返回。开窗定位和交焦点要等这两样:
    /// 机器忙的时候(别的程序在编译)开窗那一下它们可能都还没好,定位落空,焦点随后又被系统交给搜索框。
    func waitUntilListReady(minRows: Int, timeout: Double = 2) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let window, window.isKeyWindow,
               let table = Self.firstTable(in: window.contentView), table.numberOfRows >= minRows { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// 把键盘焦点交给窗口里那张列表(侧栏的歌曲列表,窗口里唯一的 NSTableView),直接换 AppKit 的第一响应者。
    func focusList() {
        guard let window, let table = Self.firstTable(in: window.contentView) else { return }
        window.makeFirstResponder(table)
    }

    /// 窗口上挂着面板(同曲条目、解析决策、确认框之类)。
    var hasAttachedSheet: Bool { window?.attachedSheet != nil }

    private static func firstTable(in view: NSView?) -> NSTableView? {
        guard let view else { return nil }
        if let table = view as? NSTableView { return table }
        for subview in view.subviews {
            if let table = firstTable(in: subview) { return table }
        }
        return nil
    }

    /// 拖动/缩放停下来之后再落盘,不去抖的话拖动期间每帧一次 UserDefaults 写(侧栏宽度同样是松手才落盘)。
    private func schedulePersistFrame() {
        persistFrameTask?.cancel()
        persistFrameTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.persistFrame()
        }
    }

    private func persistFrame() {
        // 窗口还没真正上屏时 frame 可能是 SwiftUI 给的中间值,不足为据。
        guard let window, window.isVisible else { return }
        // 先对账再写:拔屏时系统挪窗口的 didMove 比屏幕变化的通知先到。用户亲手挪过就以它为准。
        if userRepositioned {
            userRepositioned = false
            isBorrowingScreen = false
        } else {
            reconcileScreens(window)
            guard !isBorrowingScreen else { return }
        }
        let defaults = UserDefaults.standard
        defaults.set(NSStringFromRect(window.frame), forKey: Self.frameKey)
        // 屏幕认不出来(极少数情况 window.screen 为 nil)时把旧值清掉,而不是留一个跟
        // 这次 frame 对不上的屏幕 ID——下次恢复会拿错屏幕做校验。
        if let screen = window.screen, let id = ScreenIdentity.id(of: screen) {
            defaults.set(id, forKey: Self.screenKey)
        } else {
            defaults.removeObject(forKey: Self.screenKey)
        }
    }

    @discardableResult
    private func restorePersistedFrame(_ window: NSWindow) -> Bool {
        guard let frame = Self.restoredFrame() else { return false }
        window.setFrame(frame, display: false)
        return true
    }

    /// 存的 frame 摆回去该在哪。认屏幕:存过 ID 就必须那块屏还在,不在 = 显示器配置换了,旧坐标没有意义,返回 nil。
    /// 夹进那块屏能待的范围(`WindowFrameFit.reachableFrame`):存的时候分辨率 / 缩放可能跟现在不同,不夹会有一截挂在屏幕外。
    private static func restoredFrame() -> NSRect? {
        let defaults = UserDefaults.standard
        guard let raw = defaults.string(forKey: frameKey) else { return nil }
        let saved = NSRectFromString(raw)
        guard saved.width > 0, saved.height > 0,
              let id = defaults.string(forKey: screenKey),
              let screen = ScreenIdentity.screen(withID: id) else { return nil }
        return WindowFrameFit.clamp(saved, into: WindowFrameFit.reachableFrame(screen: screen.frame, visible: screen.visibleFrame))
    }

    /// 屏幕变了(插拔、改分辨率),或者要落盘之前:窗口跟盘上记的那块屏对一次账(判断在 `WindowScreenAffinity`)。
    private func reconcileScreens(_ window: NSWindow) {
        let connected = Set(NSScreen.screens.compactMap { ScreenIdentity.id(of: $0) })
        switch WindowScreenAffinity.onScreensChanged(savedScreenID: UserDefaults.standard.string(forKey: Self.screenKey),
                                                     connected: connected, borrowing: isBorrowingScreen) {
        case .keep:
            break
        case .startBorrowing:
            isBorrowingScreen = true
            persistFrameTask?.cancel()
            persistFrameTask = nil
        case .returnHome:
            isBorrowingScreen = false
            if let home = Self.restoredFrame(), home != window.frame { window.setFrame(home, display: true) }
        }
    }
}

/// 用一个零尺寸的 NSView 拿到真实 NSWindow 交给 controller——跟 LyricsWindowView.swift
/// 的 LyricsWindowCapture 同一个套路。
private struct LyricsManagerWindowCapture: NSViewRepresentable {
    let controller: LyricsManagerWindowFramePersistence
    let surface: SettingsWindowSurface

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            if let window = view.window {
                controller.attach(window)
                surface.attach(window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window {
            controller.attach(window)
            // 推到下一拍:attach 会改 @Published 的 isVisible,不能在视图更新当中改。
            DispatchQueue.main.async { surface.attach(window) }
        }
    }
}

// 歌词管理窗口:浏览目前引擎缓存了哪些歌的歌词、来源是什么,支持手动纠正内容、
// 联网重新搜索候选歌词(见 LyricsSearchSheet/LyricsSearchService)、
// 或整条删除(强制下次播放重新解析)。改动交给引擎执行(见 EnrichCacheStore 顶部注释)。
//
// 版面:左边一块浮起来的玻璃侧栏(搜索、状态胶囊、列表,宽度能拖,见 LyricsManagerSidebarWidth),右边是选中那首的
// 详情(封面氛围头部、预览 / 逐句编辑)、缺歌词的说明,或多选时的批量面板。场景挂 .windowStyle(.hiddenTitleBar),
// 内容铺到顶,红绿灯落在侧栏左上角。界面零件在 LyricsManagerParts.swift。
struct LyricsManagerView: View {
    @ObservedObject private var store = EnrichCacheStore.shared
    // 窗口位置/尺寸/所在屏幕的持久化,见 LyricsManagerWindowFramePersistence 类头注。
    @StateObject private var windowFrame = LyricsManagerWindowFramePersistence()
    // 窗口看不看得见(遮挡 / 最小化 / 在别的桌面)。看不见时列表那个轮询整个停掉:自动匹配期间缓存文件
    // 每搜完一首就变,不停的话被挡住的窗口也会跟着反复解析整份缓存。
    @StateObject private var windowSurface = SettingsWindowSurface()
    /// 关着的窗口里列表和详情那块攥着整份列表摘要;拆它要卡主线程几秒,等锁屏 / 显示器睡眠再拆(见 ClosedWindowContent)。
    /// 根视图上的 `@State`(搜索、筛选、编辑缓冲)不在那块里,留到下次开窗。
    @StateObject private var closedContent = ClosedWindowContent()
    // 只为了让这个独立窗口(跟 SettingsView 不在同一棵视图树里)在手动切换语言时
    // 重新渲染。经 AppLanguageObserver 窄代理(见文件顶部),不整对象订阅 AppSettings。
    @ObservedObject private var languageSettings = AppLanguageObserver.shared
    // 窗口开着期间跟着换歌自动重新定位,见 LyricsManagerNowPlayingObserver 类头注。
    @StateObject private var nowPlaying = LyricsManagerNowPlayingObserver()
    // searchText 是搜索框里正在打的内容;committedSearchText 才是真正喂给 filtered 的那份,停手 150 毫秒(commitSearch)
    // 或按回车时才同步,删空时立刻同步。两者不能合并:filtered 的缓存键 filterToken 若直接拼 searchText,每敲一个字符
    // 就要把全库重新过滤、排序一遍。
    @State private var searchText = ""
    @State private var committedSearchText = ""
    @State private var searchCommitTask: Task<Void, Never>?
    @FocusState private var searchFieldFocused: Bool
    // 多选,支持 Cmd 点选/Shift 连选。
    // 三态由 selectedKeys.count 决定:0 = 空占位,1 = 单曲详情页,≥2 = 批量操作面板。
    @State private var selectedKeys: Set<String> = []
    // 列表(LyricsManagerSongTable)跟这一份双向同步,它再跟 selectedKeys 在 songList 上互相同步,拦截见 listSelectionChanged。
    // 放在 @State 里、不当 @StateObject:别改成 @State 的 Set 再 onChange(of:) 它 —— body 读了它,每换一次选中整个窗口的
    // body 要多算一遍。
    @State private var listSelection = LyricsManagerListSelection()
    // 选中、列表有键盘焦点的那几行,各行自己读(见 LyricsManagerSongListRow)。放在 @State 里、不当 @StateObject:它一变,整个窗口的
    // body 不用跟着重算。
    @State private var listEmphasis = LyricsManagerListEmphasis()
    // 正在放的那首和它的封面,各行自己读(见 LyricsManagerListNowPlaying)。放在 @State 里、不当 @StateObject,理由同上。
    @State private var listNowPlaying = LyricsManagerListNowPlaying()
    /// 列表那张表格:交焦点、滚到某一行走它(见 LyricsManagerSongTable)。
    @State private var songTable = LyricsManagerSongTableController()
    // 待删 key 的**快照**。删除确认弹窗一律只读这一份,绝不在弹窗回调里现读 selectedKeys:
    // 弹窗弹出时 List 会失去 first responder,已知会出现 selection 被系统清空的情况,现读
    // 可能读到空集(什么都没删、用户以为删了)或读到中途被改过的集合。
    @State private var pendingDeleteKeys: [String] = []
    @State private var showBatchDeleteConfirm = false
    // 删完之后选中清空、右侧变回空占位:列表标题旁闪一下「已删除」,1 秒后收起。
    @State private var showDeletedFeedback = false
    @State private var editedLyrics = ""
    // 编辑用的**正文**(元信息标签行 / 署名行摘掉),不是 editedLyrics 本身;editedLyrics 仍是完整原文、
    // 保存 / 指纹 / 采纳都只认它。两者靠 LyricsBodyEdit 互拼,接法见其头注。
    @State private var editedLyricsBody = ""
    @State private var lyricsBodyEdit = LyricsBodyEdit(lyrics: "")
    @State private var editedTr = ""
    // 译文、读音同样只编辑正文,跟 editedLyrics/editedLyricsBody 是同一套 LyricsBodyEdit 互拼。
    @State private var editedTrBody = ""
    @State private var trBodyEdit = LyricsBodyEdit(lyrics: "")
    @State private var editedRoma = ""
    @State private var editedRomaBody = ""
    @State private var romaBodyEdit = LyricsBodyEdit(lyrics: "")
    /// 振假名那一列(日文歌编辑读音时):每句一行、时间戳跟正文那一句一样,有汉字的句子写成「明日《あした》」(UserReading)。
    /// 只在编辑时有,打开编辑时按现在显示的读音生成(kanaMarkupBody),存盘时改过的句子交成 `lyrics_kana_user`。
    @State private var editedKanaBody = ""
    /// 编辑读音时那一列编辑罗马音还是振假名。
    @State private var readingColumn: LyricsManagerReadingColumn = .romaji
    // 逐字歌词改的不是 LRC,是逐字拼出来的每一行(只改字,见 LyricsWordTimingEdit):editedWordText 是完整的
    // 摊开文本,编辑时用的是摘掉署名行之后的正文,跟上面那几对同一套互拼。
    @State private var editedWordText = ""
    @State private var editedWordBody = ""
    @State private var wordBodyEdit = LyricsBodyEdit(lyrics: "")
    @State private var loadedWordText = ""
    /// 载入时的逐字原文,「保存修改」以它为底套回改动;空 = 这首没有能摊开的逐字行,改的是 LRC。
    @State private var loadedYRC = ""
    /// 上一次保存里有几句的逐字时间是按字数估的,保存之后说一声。
    @State private var saveEditNote: String?
    // 编辑缓冲属于哪一首、载入时是什么。编辑状态挂在整个窗口上(不是详情页自己的),详情页卸载再装回来
    // (取消选中再选另一首)时 onChange(of: key) 不触发 —— 所以异步结果(重新匹配、采纳候选、保存完成)写回编辑缓冲
    // 之前都要核对 editingKey;保存时据 loaded* 判断哪几格用户真的改过(没改的交盘上此刻的值,见 saveEdits)。
    @State private var editingKey: String?
    @State private var loadedLyrics = ""
    @State private var loadedTr = ""
    @State private var loadedRoma = ""
    // 这首的正文此刻读不回来(EnrichCacheStore.detail 的 complete == false):编辑缓冲是空的,不许保存,
    // 否则会把盘上的歌词、译文、罗马音一起清掉。
    @State private var detailIncomplete = false

    /// 编辑缓冲里有没保存的改动。只在编辑中算:预览状态下进不了编辑框,缓冲跟盘上不一样只可能是缓冲被意外改写,
    /// 不能拿它弹「有未保存的修改」(见 11 章决策 134)。
    private var isEditorDirty: Bool {
        editMode != .preview && editorBufferDiffers
    }

    private var editorBufferDiffers: Bool {
        editedLyrics != loadedLyrics || editedTr != loadedTr || editedRoma != loadedRoma || editedWordText != loadedWordText
            || (editBase.map { editedKanaBody != $0.kana } ?? false)
    }

    /// 从预览进编辑前:缓冲跟盘上不一样就记一行(哪几格、长度),按盘上那份重载,别把意外改写的内容当成底稿带进编辑;
    /// 一样也把四格正文按完整原文重拆一遍,预览时没写回的旧正文不带进编辑框。
    private func discardStalePreviewBuffer() {
        guard editMode == .preview, let key = editingKey else { return }
        defer {
            if let summary = store.summary(forKey: key) { resetBodyEdits(title: summary.title, artist: summary.artist, split: true) }
        }
        guard editorBufferDiffers else { return }
        editLog.notice("""
            editor buffer differs in preview, reloading: key=\(key, privacy: .public) \
            lyrics=\(editedLyrics.count, privacy: .public)/\(loadedLyrics.count, privacy: .public) \
            word=\(editedWordText.count, privacy: .public)/\(loadedWordText.count, privacy: .public) \
            tr=\(editedTr.count, privacy: .public)/\(loadedTr.count, privacy: .public) \
            roma=\(editedRoma.count, privacy: .public)/\(loadedRoma.count, privacy: .public)
            """)
        loadDetail(key: key)
    }
    // 单曲歌词时间轴偏移——输入框显示/编辑的秒数字符串。跟下面的 `offsetContent`
    // 分开存,是因为算 LyricsOffsetStore 的 key 必须用磁盘上实际持久化的歌词内容,不能
    // 用 editedLyrics(编辑中还没保存的文本还没生效到播放端,拿它算出来的 key 会跟真正播放时用的 key 对不上)。
    @State private var editedOffsetSeconds = ""
    /// 输入框上一次按存储回填的值(`showStoredOffset`)。
    @State private var shownStoredOffsetMs: Int?
    @State private var offsetContent = LyricsOffsetContent.none
    /// 同一首歌的其它写法:这首自己没调过时,输入框显示、加减、重置都按读穿来的值(见 LyricsOffsetSiblings)。
    @State private var offsetSiblings = LyricsOffsetSiblings.none
    // 输入框里的值是借同一首歌另一种写法的时,借的那条写法给人看的名字(见 refreshOffsetState)。
    @State private var offsetBorrowedFrom: String?
    // 单曲时间轴校正值:「⋯」菜单里「已校准 N 首 / 清空」要跟着实时变(整对象订阅是安全的
    // —— 它只在用户动作时发布,不在播放热路径上,见 LyricsOffsetStore.trackOffsetCount)。
    @ObservedObject private var offsets = LyricsOffsetStore.shared
    // 已校准名单:列表的「已校准」胶囊、详情页那颗「已校准」标签和它下面那句说明认它(见 LyricsPinStore)。
    @ObservedObject private var pins = LyricsPinStore.shared

    // MARK: - 「重新自动匹配」
    //
    // 跟隔壁「搜索候选歌词」的区别:那个是把候选摆出来让人挑,这个是**请引擎对这一首跑一轮重评**
    // (LyricsRematch):冠军按设置里的「匹配算法」选,换不换、写哪些字段跟后台重评是同一个函数,这里只发请求、
    // 报进度、按结论说一句话。
    //
    // 所有状态都带 key:详情页的状态是 View 级 @State、靠 onChange(of: key) 重载,不带 key 的话
    // A 歌跑出来的结果会画在 B 歌的页面上。
    @State private var rematchRunningKey: String?
    /// 「搜索歌词…」窗口那边也可能正在重新匹配(见 LyricsRematchActivity)。
    @ObservedObject private var rematchActivity = LyricsRematchActivity.shared
    /// 在等的那一轮的请求 id,换歌时拿它叫停。
    @State private var rematchRequestID: String?
    @State private var rematchDone = 0
    @State private var rematchTotal = 0
    @State private var rematchResult: RematchOutcome?
    /// 单调换代:轮询和收尾都 guard 它,防"上一轮的收尾把新一轮的进行中状态关掉"
    /// (照抄 LyricsSearchSheet.load 里 searchGeneration 那套)。
    @State private var rematchGeneration = 0

    private struct RematchOutcome {
        let key: String
        let tone: LyricsRematch.Tone
        let text: String

        var icon: String { LyricsRematchRunner.icon(tone) }
        var tint: Color { LyricsRematchRunner.tint(tone) }
    }

    // MARK: - 详情页那一行的回声与「撤销」
    //
    // 保存修改、标 / 撤纯音乐、撤销的结果说在重新匹配结论那一行(rematchStatusRow);引擎给了 undo_id 就带一颗「撤销」,
    // 停 `LyricsEditUndo.offerSeconds`。换歌、关窗、进编辑、别的回声都作废。见 11 章决策 178。
    @State private var detailEcho: DetailEcho?
    @State private var detailUndo: DetailUndo?
    @State private var detailUndoing = false
    /// 「歌词正确」正在等引擎记下。
    @State private var settingConfirmed = false
    @State private var libraryMatches: LibraryMatches?
    /// 单调换代:回声到点收起时 guard 它,后来的回声不被前一条的计时收掉。
    @State private var detailEchoGeneration = 0

    private struct DetailEcho {
        let key: String
        let text: String
        let ok: Bool
    }

    private struct DetailUndo {
        let id: String
        let key: String
        /// 保存修改时这首的单曲偏移从旧正文的指纹搬到了新正文下(两个偏移键);撤销成功后搬回去。没搬时 nil。
        let carried: (from: String, to: String)?
        /// 撤的是「歌词正确」:不走引擎的撤销记录,直接去掉认可。
        var confirmed = false
    }

    // MARK: - 多选面板按钮行下面的回声与「撤销」
    //
    // 「全部标为纯音乐」之后说「已标为纯音乐 N 首」,引擎给了 undo_id 就带一颗「撤销」,停 `LyricsEditUndo.offerSeconds`;
    // 这几首一笔撤,有一首之后被动过就整笔拒绝。选中变了、关窗都作废。见 11 章决策 179。
    @State private var batchEcho: BatchEcho?
    @State private var batchUndoID: String?
    @State private var batchUndoing = false
    /// 单调换代,同 detailEchoGeneration。
    @State private var batchEchoGeneration = 0

    private struct BatchEcho {
        /// 标的那一刻的选中;选中变了这一行就收掉。
        let selection: Set<String>
        let text: String
        let ok: Bool
    }
    @State private var showDecisionSheet = false
    /// 「解析决策」弹窗的两槽,打开那一刻解一次(读旁路文件 + 解码),弹窗开着期间父视图重算不再重读。
    @State private var decisionSlots: DecisionSlots?
    private struct DecisionSlots {
        let key: String
        let latest: LyricsResolutionDecision?
        let applied: LyricsResolutionDecision?
    }
    @State private var showSongVersions = false
    /// 链接带了 `evidence=1`:这一次打开「同曲条目」就展开「匹配依据」;面板关掉就放下。
    @State private var songVersionsShowEvidence = false
    /// 链接带了 `compare=<写法键>`:这一次打开「同曲条目」就选中那一条的对照;面板关掉就放下。
    @State private var songVersionsCompare: String?
    // 这首歌内容不同的几份手改原件(两份以上才有提示,见 manualConflictRow);载入详情时算。
    @State private var manualConflictKeys: [String] = []
    @State private var confirmManualConflict = false
    // 歌词同步开着、这条的共享组里还有别的写法:标 / 撤纯音乐会连它们一起改(引擎 set_instrumental,18 章决策 32)。
    @State private var instrumentalFollowsGroup = false
    // 「保存修改」点了之后闪一下「已保存」+ 对勾,1 秒后变回去。
    @State private var showSaveEditFeedback = false
    /// 「保存修改」正在等盘上重读和引擎写入:这期间再按一次(⌘S 连按、保存后切歌那条)不另起一轮。
    @State private var isSavingEdits = false
    // 整段文本编辑里「拷贝」按钮的同款反馈:拷贝一大段文本到剪贴板本身没有任何肉眼可见的变化。
    @State private var showCopyLyricsFeedback = false
    @State private var sourceFilter: SourceFilter = .all
    @State private var kindFilter: KindFilter = .all
    /// 侧栏状态胶囊选的那一类,判定在 LyricsManagerStatus。
    @State private var statusFilter: LyricsManagerStatus = .all
    // 引擎侧「补空扫描」的进度快照(LyricsFillSweep,进度文件按 mtime 读),由列表那个
    // 轮询 .task 刷新;nil = 这个引擎进程还没跑过任何一轮。「⋯」里的自动匹配、侧栏底部的进度卡、
    // 多选面板的「重新自动匹配选中的…」都按它判"正在跑"来置灰/显示进度。
    @State private var fillSweepStatus: LyricsFillSweep.Info?
    // 点了自动匹配、引擎还没接手的那几秒(LyricsFillSweep.isPending):按钮置灰、进度卡先转起来,
    // 免得用户以为没点上再点一次。由点击处置 true,轮询按 isPending 清掉。
    @State private var fillSweepPending = false
    /// 点下去的是不是「重新匹配整个歌词库」:接手前那几秒进度卡上说哪一句。
    @State private var fillSweepPendingIsFull = false
    /// 进度卡上「自动匹配完了」那句说过了的那一轮(按结束时刻认),说过就收起。
    @State private var dismissedSweepReceipt: Int64?
    /// 引擎公布的全量扫库状态(打分版本号、有没有一轮没跑完);nil = 引擎还没起来过或版本太老,
    /// 那时「重新匹配整个歌词库」入口不出现(同设置页那一行)。跟自动匹配进度同一个轮询节拍读,开销是一次 stat。
    @State private var fullScanState: LyricsFullScan.State?
    @State private var confirmFullScan = false
    /// 上一次「闲时」问磁盘的时刻,见 `LyricsManagerRefresh`。
    @State private var lastIdleRefresh = Date.distantPast
    // nil = 全部歌手/专辑。歌手/专辑的候选值不是固定的几种,是从当前缓存数据里现算出来的
    // (见 distinctArtists/distinctAlbums),所以这两个直接用 String? 而不是另建一个枚举。
    @State private var artistFilter: String?
    @State private var albumFilter: String?
    // 排序不是筛选(不改变"看得见哪些",只改变"看到的顺序"),所以特意不并进 filterToken——
    // 那个 token 是 filtered 结果集的缓存键/selectedKeys 收敛的触发信号,两者都只关心
    // "集合",不关心顺序,混进去只会让缓存判断多背一个跟"集合"无关的维度。
    /// 排序和分组记在 UserDefaults,下次开窗照旧;存的值认不出来时回到「更新时间 新→旧」(见 11 章决策 84、87)。
    @AppStorage("np:lyricsManagerSortOption") private var sortOption: LyricsSortOption = .updatedDescending
    /// 列表按专辑分组。
    @AppStorage("np:lyricsManagerGroupByAlbum") private var groupByAlbum = false
    // 点了「刷新」却没有任何肉眼可见的变化时(比如内容根本没变),用户很容易以为按钮没
    // 反应——短暂切换成对勾,1 秒后自动变回去。
    @State private var showRefreshedFeedback = false
    @State private var showClearAllConfirm = false
    /// 「导入歌词文件夹…」选好的文件夹,有值时弹预览面板(LyricsBatchImportSheet)。
    @State private var batchImportRequest: LyricsBatchImportRequest?
    /// 「导入库…」面板(LyricsImportLibrarySheet)。
    @State private var showImportLibrary = false
    /// 「清理无效记录」确认框开着时要删的那几条,点菜单那一刻拍下来(确认框开着期间列表可能重读)。
    @State private var pendingCleanupKeys: [String] = []
    @State private var showCleanupConfirm = false
    // 跟上面那个刻意分开:清缓存(歌词内容)和清时间轴校正是两件独立的事,两条路都开着、
    // 互不连带 —— 校正值是用户一句句听出来的,比歌词内容宝贵得多(见 LyricsOffsetStore
    // 类型注释里"故意跟 EnrichCacheStore 彻底分开存"那一段)。
    @State private var showClearOffsetsConfirm = false
    @State private var showClearRadioOffsetsConfirm = false
    // 「从自动备份恢复」用的三个状态。快照列表在菜单打开那一刻现读(autoSnapshots() 只
    // stat 目录,廉价),不常驻 @State —— 常驻的话清空之后新打的那份不会出现在菜单里。
    @State private var pendingRestoreSnapshot: LyricsBackupStore.Snapshot?
    @State private var showRestoreSnapshotConfirm = false
    @State private var restoreSnapshotResult: String?
    // "这次开窗还没有自动定位过当前播放的歌"。不能靠"selectedKeys 是空的"来判断这是不是
    // 一次全新的开窗——SwiftUI 的 Window scene 关掉之后**并不销毁根视图**,@State 原样
    // 留着,第二次打开时 selectedKeys 还是上次选的那一条。
    // 窗口关闭时(根视图 .onDisappear)置回 true,所以是"每次开窗定位一次"而不是"整个 App
    // 生命周期只定位一次";用它当闸也顺带挡住 List 重新 onAppear 把用户当前选中项抢走这种误伤。
    @State private var pendingAutoFocus = true
    /// 「同曲条目」里点了「在列表中显示」:由列表那边接住、滚到这一行。
    @State private var pendingListReveal: String?

    /// "这首歌正在联网搜歌词、引擎还没写出任何结论"这段窗口期的占位行。nil = 当前没有需要补的占位——
    /// 可能是没在播、也可能是缓存里已经有真实条目了。见 `refreshPlaceholder()`。
    @State private var placeholderSummary: EnrichCacheStore.Summary?

    /// 侧栏宽度(存下来的那份;窗口窄时实际画多宽见 LyricsManagerSidebarWidth.shown)。
    @State private var sidebarWidth: Double = LyricsManagerView.storedSidebarWidth
    /// 一次拖拽开始那一刻的宽度:按"起点 + 累计位移"算,不在当前值上叠增量。
    @State private var sidebarDragStart: Double?
    @State private var showSourcePicker = false
    @State private var showArtistPicker = false
    @State private var showAlbumPicker = false
    @State private var showFilterPopover = false
    /// 正在放的这首在列表里对应哪一条(含占位行),见 resolveNowPlayingKey。
    @State private var nowPlayingKey: String?
    /// 「⋯ → 写入歌曲文件…」的状态和动作;正在放的本地文件从 NowPlayingLocalFileModel 来(11 章决策 162)。
    @StateObject private var writeback = LyricsWritebackController()
    @ObservedObject private var nowPlayingLocalFile = NowPlayingLocalFileModel.shared

    /// 右边是预览还是在编辑,见 LyricsManagerEditMode。
    @State private var editMode: LyricsManagerEditMode = .preview
    /// 打开编辑那一刻的正文,逐句格子据此标哪几句改过、「还原」还原到哪。
    @State private var editBase: EditBase?
    @FocusState private var focusedLine: LyricsManagerLineFocus?
    /// 原文 / 原文 + 译文 / 原文 + 读音,跟搜索候选歌词的预览记在同一个偏好键。
    @AppStorage(LyricsManagerDisplayMode.defaultsKey) private var displayMode: LyricsManagerDisplayMode = .translation
    @State private var followPlayback = true
    /// 预览的行:不带读音的一份,带读音的一份(「原文 + 读音」那一档)。只在这首的正文、读音或设置里读音的文字种类变了时重算。
    @State private var previewRows: [LyricsPreviewRow] = []
    @State private var romanizedRows: [LyricsPreviewRow] = []
    @State private var previewInputs: [String] = []
    /// 这首按设置里开着的文字种类,有没有至少一句读音显示得出来;没有时「原文 + 读音」灰掉。
    @State private var romanizationAvailable = false
    /// 灰掉是因为设置里没给这首的语言标读音(缓存里存着读音,或者歌词里有能标读音的字),不是这首本来就标不了。
    @State private var romanizationOffInSettings = false
    /// 只有纯文本兜底的那首,右边显示的就是它。
    @State private var plainLyricsText = ""
    /// 编辑里有没保存的改动时,点到的那一批先记在这里,等用户在提示里选了再换。
    @State private var pendingSelection: Set<String>?
    @State private var showUnsavedEditAlert = false
    @State private var showDiscardEditConfirm = false
    @State private var markingInstrumental = false

    private struct EditBase: Equatable {
        let key: String
        /// 逐字歌词是 editedWordBody,其余是 editedLyricsBody。
        let main: String
        let tr: String
        let roma: String
        /// 振假名那一列打开编辑时的样子;不是日文歌时为空。
        let kana: String
    }

    private var hasActiveFilters: Bool {
        statusFilter != .all || sourceFilter != .all || kindFilter != .all || artistFilter != nil || albumFilter != nil
    }

    /// 「筛选」弹出层里有没有选着东西(歌词类型、来源、歌手、专辑):按钮上标一个点。
    private var hasPopoverFilters: Bool {
        kindFilter != .all || sourceFilter != .all || artistFilter != nil || albumFilter != nil
    }

    // 归并字典(歌手/专辑展示名、筛选下拉候选)全部下沉进 EnrichCacheStore,
    // 随 summaries 重建一次,不按行现算——按行现算要为专辑归并付一次 O(N) 次 ICU 变换
    // (锚点见 EnrichCacheStore.albumDisplayMap 的注释)。展示歌手名同样下沉(Summary.displayArtist)。

    private func albumDisplay(_ album: String) -> String {
        Self.albumDisplay(album, in: store.albumDisplayMap)
    }

    static func albumDisplay(_ album: String, in map: [String: String]) -> String {
        TrackNameDisplay.cleaned(map[toSimplified(album).lowercased()] ?? album)
    }

    /// filtered 的缓存盒。@State 里包一个引用类型,让下面的计算属性能在 body 求值过程中
    /// 写缓存(View struct 本身不可变)—— filtered 在一次 body 构建里被独立求值好几处
    /// (列表数据源、标题计数、右键菜单、批量面板),不缓存就是每处一遍全量过滤。
    private final class FilteredCache {
        var token = "\u{0}"
        var generation = -1
        var result: [EnrichCacheStore.Summary] = []
        /// sortedFiltered 的缓存:result 重算过(置 nil)或排序方式变了才重排。
        var sortedFor: LyricsSortOption?
        var sorted: [EnrichCacheStore.Summary] = []
        // 下面几份都从上面两份派生,一次 body 里各要求值好几遍(⋯ 菜单、标题、快捷键、批量面板),
        // 而编辑格子每敲一个字都重算 body:不缓存就是每个键把全库再过好几遍。
        // result 重算时清 selectable,sorted 重排时清后三份;retryableAll 和胶囊计数只跟 summaries 代数走。
        var selectable: [EnrichCacheStore.Summary]?
        var selectedVisible: (keys: Set<String>, result: [String])?
        /// 筛选结果里能操作的那些 key(占位行除外),result 重算时清。
        var visibleKeys: Set<String>?
        var retryableVisible: [String]?
        var groups: [AlbumGroup]?
        var albumEntries: [AlbumListEntry]?
        var retryableAllGeneration = -1
        var retryableAll: [String] = []
        var noResponderGeneration = -1
        var noResponderRetryable: [String] = []
        var countsGeneration = -1
        var counts: [LyricsManagerStatus: Int] = [:]
        var cleanupGeneration = -1
        var cleanup: [String] = []
        var kindCounts: [LyricsKind: Int] = [:]
        // 三份结果各自记下算的时候那份校准名单:「手动调整」和清理判据按名单算,在歌词窗口、菜单栏调偏移时名单会变而
        // summaries 代数不变,只认代数的话计数、筛选和清理名单要等下一次列表重读才跟上(见 11 章决策 92)。
        var pins: [String: Int]?
        var countsPins: [String: Int]?
        var cleanupPins: [String: Int]?
        /// 选着的歌手有哪些专辑(归并键、算的时候的 summaries 代数、结果),见 albumOptions。
        var artistAlbums: (artist: String, generation: Int, albums: [LyricsManagerFacet])?

        /// 拆关着的窗口之前调:清回初值、放掉攥着的整份摘要。原地清,别换成新实例:关着的窗口里键盘快捷键那些闭包抓着的视图值
        /// 还指着这一个,换掉的话旧的连同整份摘要照样留着。新加字段要在这里一起清(selftest 对着字段清单查)。
        func clear() {
            token = "\u{0}"
            generation = -1
            result = []
            sortedFor = nil
            sorted = []
            selectable = nil
            selectedVisible = nil
            visibleKeys = nil
            retryableVisible = nil
            groups = nil
            albumEntries = nil
            retryableAllGeneration = -1
            retryableAll = []
            noResponderGeneration = -1
            noResponderRetryable = []
            countsGeneration = -1
            counts = [:]
            cleanupGeneration = -1
            cleanup = []
            kindCounts = [:]
            pins = nil
            countsPins = nil
            cleanupPins = nil
            artistAlbums = nil
        }
    }
    @State private var filteredCache = FilteredCache()

    private var filtered: [EnrichCacheStore.Summary] {
        // 关着的窗口要拆了(内容已换成占位)时别再填缓存:被换掉的那块拆掉之前还会再求值一次,填进去的整份摘要就跟着留下。
        if closedContent.released { return [] }
        // 缓存键 = 全部筛选状态(filterToken,本来就为 onChange 拼好了)+ summaries 代数 + 校准名单。
        let generation = store.summariesGeneration
        let token = filterToken
        let pinned = pins.pins
        if filteredCache.token == token, filteredCache.generation == generation, filteredCache.pins == pinned {
            return filteredCache.result
        }
        // 基线埋点(临时,见 LyricsManagerBaseline)。只量这条"真重算"的路 —— 命中缓存
        // 那条一次 body 求值要走好几遍,记了只会把日志刷爆、也没有信息量。
        let recomputeStart = CFAbsoluteTimeGetCurrent()
        // 循环不变量提到过滤循环外算一次;逐行侧全部用 Summary 的预计算归一化键,谓词只剩字符串比较。
        let q = committedSearchText.lowercased()
        let af = artistFilter.map { toSimplified($0).lowercased() }
        let bf = albumFilter.map { toSimplified($0).lowercased() }
        // 「正在搜索」占位行(见 refreshPlaceholder)并进同一份基础列表,跟真实条目过同一套筛选谓词。
        // 缓存里已经有这一首就不并:占位行要等 refreshPlaceholder 才撤,这期间并进去列表里就有两行同一个键,表格把两行
        // 都标成选中,撤掉占位行后多出来的那个选中落到下一行(常是下一组的组头),见 11 章决策 118。
        let placeholder = placeholderSummary.flatMap { store.hasEntry(forKey: $0.key) ? nil : $0 }
        let base = placeholder.map { store.summaries + [$0] } ?? store.summaries
        // 正在编辑的那一首始终留在列表里:筛掉的话选中跟着收掉,详情页和保存条一起不见(见 11 章决策 92)。
        let kept = editMode == .preview ? nil : editingKey
        let result = base.filter { s in
            if s.key == kept { return true }
            if !q.isEmpty, !s.matchesSearch(q) { return false }
            // 大小写/繁简不敏感比较(归并键口径,见 Summary.normPrimaryArtist/normAlbum)。
            if let af, s.normPrimaryArtist != af { return false }
            if let bf, s.normAlbum != bf { return false }
            guard sourceFilter.matches(s.lyricsSource) else { return false }
            // 歌词类型和「缺歌词」都跟设置页「歌词库」统计同一个阶梯(LyricsKind.classify):标了纯音乐的条目存着歌词也只算
            // 纯音乐,有歌词的条目不算纯文本,筛出来的数跟统计对得上。
            let kind = Self.kind(s)
            if case let .only(wanted) = kindFilter, kind != wanted { return false }
            // 「正在搜索」占位行只在「全部」里出现:它还没有任何结论。
            if statusFilter != .all {
                guard !s.isSearching, statusFilter.matches(statusFacts(s, kind: kind)) else { return false }
            }
            return true
        }
        filteredCache.token = token
        filteredCache.generation = generation
        filteredCache.pins = pinned
        filteredCache.result = result
        filteredCache.sortedFor = nil
        filteredCache.selectable = nil
        filteredCache.visibleKeys = nil
        LyricsManagerBaseline.logFilter(
            inCount: base.count, outCount: result.count,
            elapsedMS: LyricsManagerBaseline.ms(since: recomputeStart))
        return result
    }

    private static func kind(_ s: EnrichCacheStore.Summary) -> LyricsKind {
        LyricsKind.classify(hasWordTiming: s.hasWordTiming, hasLyrics: s.hasLyrics,
                            hasPlainTextFallback: s.hasPlainTextFallback, isInstrumental: s.isInstrumental)
    }

    private func statusFacts(_ s: EnrichCacheStore.Summary, kind: LyricsKind) -> LyricsManagerStatus.Facts {
        LyricsManagerStatus.Facts(kind: kind, isManual: s.isManualOriginal, isPinned: pins.isPinned(s.key),
                                  isLowConfidence: LyricsManagerStatus.isLowConfidence(score: s.lyricsScore, kind: kind,
                                                                                       isManual: s.isManual,
                                                                                       hasManualPick: !s.manualPickSHA.isEmpty,
                                                                                       isConfirmed: s.isConfirmed))
    }

    private func isLowConfidence(_ s: EnrichCacheStore.Summary) -> Bool {
        statusFacts(s, kind: Self.kind(s)).isLowConfidence
    }

    /// 每个状态胶囊上的数,全库口径(跟设置页「歌词库」一样,不随搜索和别的筛选变)。
    private var statusCounts: [LyricsManagerStatus: Int] {
        refreshCounts()
        return filteredCache.counts
    }

    /// 「清理无效记录」会删的那几条(判据见 LyricsManagerCleanup),正在放的那首不算。跟胶囊计数一样随 summaries 代数和校准名单
    /// 重算。歌手传给人看的那个:网易云云盘里的歌播放器不报歌手,引擎认出来了就不算「没有歌手」。
    private var cleanupKeys: [String] {
        let generation = store.summariesGeneration
        let pinned = pins.pins
        if filteredCache.cleanupGeneration != generation || filteredCache.cleanupPins != pinned {
            filteredCache.cleanup = store.summaries.filter {
                LyricsManagerCleanup.isInvalid(artist: $0.shownArtist, kind: Self.kind($0), isManual: $0.isManual,
                                               isPinned: pins.isPinned($0.key), durationSecs: $0.durationSecs)
            }.map(\.key)
            filteredCache.cleanupGeneration = generation
            filteredCache.cleanupPins = pinned
        }
        return filteredCache.cleanup.filter { $0 != nowPlayingKey }
    }

    /// 「歌词类型」每一档的数,口径同 statusCounts。
    private var kindCounts: [LyricsKind: Int] {
        refreshCounts()
        return filteredCache.kindCounts
    }

    private func refreshCounts() {
        let generation = store.summariesGeneration
        let pinned = pins.pins
        guard filteredCache.countsGeneration != generation || filteredCache.countsPins != pinned else { return }
        let facts = store.summaries.map { statusFacts($0, kind: Self.kind($0)) }
        filteredCache.counts = LyricsManagerStatus.counts(facts)
        filteredCache.kindCounts = Dictionary(facts.map { ($0.kind, 1) }, uniquingKeysWith: +)
        filteredCache.countsGeneration = generation
        filteredCache.countsPins = pinned
    }

    /// 在搜、排序又是默认的「更新时间 新→旧」时按相关度排(歌名开头命中 > 歌名里命中 > 歌手 > 专辑,同档按更新时间)。
    private var sortsByRelevance: Bool { !committedSearchText.isEmpty && sortOption == .updatedDescending }

    /// `filtered` 按当前排序方式排好的版本——List 的数据源、以及一切"顺序对用户可见"的
    /// 地方(比如 orderedVisibleKeys 那份删除计划)都该用这个,而不是 `filtered` 本身。
    ///
    /// 跟 `filtered` 共用缓存盒:一次 body 里要求值好几遍,而编辑格子在同一个视图里,每敲一个字都会重算 body。
    /// 全库八千多条时重排一遍默认顺序约 20ms、别的排序约 100ms,不缓存就是每个键几十到几百毫秒的卡顿。
    private var sortedFiltered: [EnrichCacheStore.Summary] {
        let base = filtered
        if filteredCache.sortedFor == sortOption { return filteredCache.sorted }
        var sorted = sortOption.sorted(base)
        if sortsByRelevance {
            let q = committedSearchText.lowercased()
            let ranks = sorted.map { s in
                LyricsManagerSearch.relevance(query: q, title: s.searchTitleLower,
                                              artists: [s.searchArtistLower, s.searchDisplayArtistLower],
                                              album: s.searchAlbumLower) ?? Int.max
            }
            sorted = sorted.indices.sorted { a, b in ranks[a] != ranks[b] ? ranks[a] < ranks[b] : a < b }.map { sorted[$0] }
        }
        filteredCache.sortedFor = sortOption
        filteredCache.sorted = sorted
        filteredCache.selectedVisible = nil
        filteredCache.retryableVisible = nil
        filteredCache.groups = nil
        filteredCache.albumEntries = nil
        return sorted
    }

    /// 按专辑分组时的一组:同一张专辑(归并键同 albumDisplay)、同一位主歌手的歌。
    struct AlbumGroup: Identifiable {
        let id: String
        let album: String
        var artist: String
        var items: [EnrichCacheStore.Summary]
    }

    /// 按专辑分组时列表里的一行:组头,或者一首歌。
    enum AlbumListEntry: Identifiable {
        case header(AlbumGroup)
        case song(EnrichCacheStore.Summary, groupArtist: String)

        /// 组头的 id 带前缀,跟歌曲的缓存键(「歌手|歌名|专辑」)撞不上。
        var id: String {
            switch self {
            case let .header(group): return "album-header\u{1F}" + group.id
            case let .song(summary, _): return summary.key
            }
        }
    }

    /// albumGroups 摊平成一层:组头后面跟这一组的歌。跟 albumGroups 一起缓存,外层视图重算时交给 List 的是同一份数组,
    /// 不然每次重算都要整表重新比对一遍。
    private var albumEntries: [AlbumListEntry] {
        let groups = albumGroups
        if let cached = filteredCache.albumEntries { return cached }
        let result = groups.flatMap { group in [AlbumListEntry.header(group)] + group.items.map { .song($0, groupArtist: group.artist) } }
        filteredCache.albumEntries = result
        return result
    }

    /// 组的先后跟着当前排序里各组第一首走,组里的顺序就是当前排序。
    private var albumGroups: [AlbumGroup] {
        let base = sortedFiltered
        if let cached = filteredCache.groups { return cached }
        var order: [String] = []
        var groups: [String: AlbumGroup] = [:]
        for s in base {
            // MV 跟没有专辑的歌专辑都是空的,分开成两组:并在一起时组头随排在前面那首写成「MV」或「未知专辑」。
            let id = (s.isListedMV ? "\u{1E}" : "") + s.normAlbum + "\u{1F}" + s.normPrimaryArtist
            if groups[id] == nil {
                order.append(id)
                let album = s.isListedMV ? L10n.t("MV")
                    : (s.displayAlbum.isEmpty ? L10n.t("未知专辑") : albumDisplay(s.displayAlbum))
                groups[id] = AlbumGroup(id: id, album: album, artist: s.displayArtist, items: [])
            }
            groups[id]?.items.append(s)
        }
        let result = order.compactMap { id -> AlbumGroup? in
            guard var group = groups[id] else { return nil }
            group.artist = LyricsManagerAlbumGrouping.headerArtist(group.items.map(\.displayArtist),
                                                                   key: { toSimplified($0).lowercased() })
            return group
        }
        filteredCache.groups = result
        return result
    }

    /// 自动匹配的两个数:全库可自动匹配的、当前筛选出来可自动匹配的(见 autoMatchMenuSections)。
    private var retryableAllKeys: [String] {
        let generation = store.summariesGeneration
        if filteredCache.retryableAllGeneration != generation {
            filteredCache.retryableAll = store.summaries.filter(EnrichCacheStore.isFillSweepRetryable).map(\.key)
            filteredCache.retryableAllGeneration = generation
        }
        return filteredCache.retryableAll
    }

    /// 全库最近一轮无源应答、可自动匹配的(无源应答那一页底下那行用),同样按 summariesGeneration 只算一次。
    private var noResponderRetryableKeys: [String] {
        let generation = store.summariesGeneration
        if filteredCache.noResponderGeneration != generation {
            filteredCache.noResponderRetryable = store.summaries
                .filter { $0.missReason == .noReply && EnrichCacheStore.isFillSweepRetryable($0) }.map(\.key)
            filteredCache.noResponderGeneration = generation
        }
        return filteredCache.noResponderRetryable
    }

    private var retryableVisibleKeys: [String] {
        let base = sortedFiltered
        if let cached = filteredCache.retryableVisible { return cached }
        let keys = base.filter(EnrichCacheStore.isFillSweepRetryable).map(\.key)
        filteredCache.retryableVisible = keys
        return keys
    }

    // 只有恰好选中一条时才显示单曲详情页——detail 侧整条链(编辑缓冲区、offset 输入框、
    // 联网搜索 sheet)都建立在"当前就这一条"上,不能把多选硬塞进去。
    private var singleSelectedKey: String? {
        selectedKeys.count == 1 ? selectedKeys.first : nil
    }

    // 把全部筛选状态拼成一个字符串,只为了给 onChange 当变化信号用——否则要给每个 @State
    // 各挂一个 onChange 做同一件事(收敛选中项)。
    //
    // 分隔符用 U+001F(ASCII 单元分隔符)而不是 "|":搜索词、歌手名、专辑名里都可能出现
    // "|",那样两个不同的筛选状态理论上能拼出同一个 token,onChange 就不会触发、选中项不会
    // 被收敛(而这个收敛正是防误删的那道防线)。
    private var filterToken: String {
        let sep = "\u{1F}"
        return [
            committedSearchText, sourceFilter.id, kindFilter.id, statusFilter.rawValue,
            artistFilter ?? "", albumFilter ?? "",
            // 占位行的 key 也要算进去——它的出现/消失/换成另一首歌不会让
            // store.summariesGeneration 变(那条代数只跟 raw/真实条目有关),漏了这一项
            // filtered 的缓存盒就会在占位行刚补上/刚被真实条目顶替的那一刻还显示旧结果。
            placeholderSummary?.key ?? "",
            // 正在编辑的那一首不受筛选(见 filtered),进出编辑时结果集会变。
            editMode == .preview ? "" : (editingKey ?? ""),
        ].joined(separator: sep)
    }

    // 选中集合里"当前筛选结果中真的看得见"的那些,按列表显示顺序返回。
    //
    // 这是防误删的关键一道:filtered 是计算属性,selectedKeys 是独立 @State,行从筛选
    // 结果里消失后 SwiftUI 不保证替你把 key 从 selection 里剪掉——选中的行被筛选筛没时,
    // 界面上看不见却还留在 selection 里,而删除是不可逆的(连 lyrics/ 下导出文件一起删)。
    // 所有删除入口和所有计数都走这个函数,保证"弹窗说删 N 条" == "列表里看得见的 N 条"。
    // 按 sortedFiltered 顺序(= 列表当前实际显示的顺序)而不是 Set 顺序,这样删除计划
    // 才跟屏幕上看到的顺序一致。
    private func orderedVisibleKeys(_ keys: Set<String>) -> [String] {
        // 占位行永远排除在"可删除/可批量操作"范围之外——它不对应任何 raw 条目,删它没有
        // 意义(EnrichCacheStore.delete 本身会安全地把不存在的 key 过滤掉,这里提前排除
        // 是为了让"删除 N 条"这个数字如实反映真的会被删掉几条,不是靠下游兜底凑数)。
        sortedFiltered.compactMap { !$0.isSearching && keys.contains($0.key) ? $0.key : nil }
    }

    /// 选中里有几首在当前筛选结果中看得见,跟 `selectedVisibleKeys.count` 同一个数;只数不排,不按列表顺序整表过一遍。
    private var selectedVisibleCount: Int {
        let visible: Set<String>
        if let cached = filteredCache.visibleKeys {
            visible = cached
        } else {
            visible = Set(filtered.lazy.filter { !$0.isSearching }.map(\.key))
            filteredCache.visibleKeys = visible
        }
        return selectedKeys.reduce(0) { $0 + (visible.contains($1) ? 1 : 0) }
    }

    private var selectedVisibleKeys: [String] {
        _ = sortedFiltered // 先让缓存盒跟上当前筛选/排序,过期的 selectedVisible 会在这里被清掉
        if let cached = filteredCache.selectedVisible, cached.keys == selectedKeys { return cached.result }
        let result = orderedVisibleKeys(selectedKeys)
        filteredCache.selectedVisible = (selectedKeys, result)
        return result
    }

    // 「全选」和列表标题的计数共用这份——占位行不算进来,理由跟 orderedVisibleKeys 排除它一样:它不是一条真实记录。
    // 列表本身(filtered)仍然把占位行画出来,只是不计入计数。
    private var selectableFiltered: [EnrichCacheStore.Summary] {
        let base = filtered
        if let cached = filteredCache.selectable { return cached }
        let result = base.filter { !$0.isSearching }
        filteredCache.selectable = result
        return result
    }

    // 触发删除确认:先把待删清单快照下来再弹窗(理由见 pendingDeleteKeys 的注释)。
    private func requestDelete(_ keys: Set<String>) {
        let victims = orderedVisibleKeys(keys)
        guard !victims.isEmpty else { return }
        pendingDeleteKeys = victims
        showBatchDeleteConfirm = true
    }

    private func commitSearch() {
        // 只有拿去过滤的那份去掉首尾空白,框里打的内容不动。
        let query = LyricsManagerSearch.query(searchText)
        committedSearchText = query
    }

    /// 在某一类里搜不到时,同一个词在全部歌曲里有几首(见 countLibraryMatches)。
    private struct LibraryMatches: Equatable {
        let token: String
        let count: Int
    }

    /// 上面那个数是按哪份筛选、哪一版列表数的。
    private var libraryMatchesToken: String { filterToken + "\u{1F}\(store.summariesGeneration)" }

    /// 又在搜、又选着筛选却一首都没有:后台把全库按同一个词数一遍。只数不留,数完时条件已经变了就不要了。
    private func countLibraryMatches() async {
        guard hasActiveFilters, !committedSearchText.isEmpty else { return }
        let token = libraryMatchesToken, q = committedSearchText.lowercased(), all = store.summaries
        let count = await Task.detached(priority: .userInitiated) {
            all.reduce(0) { $0 + ($1.matchesSearch(q) ? 1 : 0) }
        }.value
        guard !Task.isCancelled, token == libraryMatchesToken else { return }
        libraryMatches = LibraryMatches(token: token, count: count)
    }

    /// 列表一行都没有时:在某一类里没搜到、全部歌曲里有,就说有几首、给一颗去看的按钮;筛选 / 关键词把全部条目滤掉了,就说清楚
    /// 并给出清除的入口;真的一条记录都没有,说一句从哪来。
    @ViewBuilder
    private var emptyListState: some View {
        let searching = !committedSearchText.isEmpty
        let found = libraryMatches.flatMap { $0.token == libraryMatchesToken && $0.count > 0 ? $0 : nil }
        switch LyricsManagerEmptyState.resolve(unreadable: store.unreadable != nil, foundElsewhere: found != nil,
                                               filtering: hasActiveFilters || searching) {
        case .unreadable:
            unreadableState
        case .foundElsewhere:
            ContentUnavailableView {
                // 只选了一样时点名是哪一类。
                Label(activeFilters.count == 1 ? String(format: L10n.t("「%@」中无匹配的歌曲"), activeFilters[0].name)
                                               : L10n.t("无符合条件的歌曲"),
                      systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text(String(format: L10n.plural("全部歌曲中找到 %@ 首", count: found?.count ?? 0), (found?.count ?? 0).formatted()))
            } actions: {
                HStack(spacing: 8) {
                    Button(L10n.t("在全部歌曲中查找"), action: resetFilters)
                    Button(L10n.t("清空搜索"), action: clearSearch)
                }
                .settingsGlassButtons()
            }
        case .filtered:
            ContentUnavailableView {
                Label(L10n.t("无符合条件的歌曲"), systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text(L10n.t("请尝试其他筛选条件或关键词"))
            } actions: {
                if hasActiveFilters {
                    Button(L10n.t("清除筛选"), action: resetFilters)
                        .settingsGlassButtons()
                }
                if searching {
                    Button(L10n.t("清空搜索"), action: clearSearch)
                        .settingsGlassButtons()
                }
            }
        case .noRecords:
            ContentUnavailableView(L10n.t("暂无歌词记录"), systemImage: "music.note.list",
                                   description: Text(L10n.t("播放过的歌曲将显示在这里")))
        }
    }

    /// 记录文件读不出来:照实说,给重读。内容坏了的再给从自动备份恢复(没有备份时不给);读不了的恢复也没用,请用户检查权限。
    private var unreadableState: some View {
        ContentUnavailableView {
            Label(L10n.t("无法读取歌词记录"), systemImage: "exclamationmark.triangle")
        } description: {
            VStack(spacing: 4) {
                if store.unreadable?.outcome == .unreadable {
                    Text(L10n.t("请检查记录文件的读取权限"))
                }
                if store.unreadable?.keepsLyricsFiles == true {
                    Text(L10n.t("歌词文件夹中的文件仍在"))
                }
            }
        } actions: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { unreadableActions }
                VStack(spacing: 8) { unreadableActions }
            }
        }
    }

    @ViewBuilder
    private var unreadableActions: some View {
        Button(L10n.t("重新读取"), action: refreshWithFeedback)
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
            .fixedSize()
        if store.unreadable?.outcome == .unreadable {
            Button(L10n.t("在访达中显示"), action: revealCacheFile)
                .settingsGlassButtons()
                .buttonBorderShape(.capsule)
                .fixedSize()
        }
        if store.unreadable?.offersRestore == true {
            SettingsGlassActionMenu(title: L10n.t("从自动备份恢复…"), height: 24,
                                    entries: LyricsBackupStore.autoSnapshots().map { snapshot in
                .action(Self.snapshotTitle(snapshot)) { requestRestore(snapshot) }
            })
        }
    }

    private func revealCacheFile() {
        NSWorkspace.shared.activateFileViewerSelecting([EnrichCacheStore.cacheURL])
    }

    private func requestRestore(_ snapshot: LyricsBackupStore.Snapshot) {
        pendingRestoreSnapshot = snapshot
        showRestoreSnapshotConfirm = true
    }

    /// 生效中的一样筛选。`name` 是选的那一项本身,`title` 是胶囊上写的(来源、歌手、专辑带上是哪一样)。
    private struct ActiveFilter: Identifiable {
        let id: String
        let name: String
        let title: String
        let clear: () -> Void
    }

    private var activeFilters: [ActiveFilter] {
        var out: [ActiveFilter] = []
        if statusFilter != .all {
            let name = Self.statusTitle(statusFilter)
            out.append(ActiveFilter(id: "status", name: name, title: name) { statusFilter = .all })
        }
        if case let .only(kind) = kindFilter {
            out.append(ActiveFilter(id: "kind", name: kind.label, title: kind.label) { kindFilter = .all })
        }
        if sourceFilter != .all {
            // 「无来源」自己说得清,不写成「来源：无来源」。
            let name = sourceFilter.label
            out.append(ActiveFilter(id: "source", name: name,
                                    title: sourceFilter == .none ? name : Self.labeled(L10n.t("来源"), name)) { sourceFilter = .all })
        }
        if let artistFilter {
            out.append(ActiveFilter(id: "artist", name: artistFilter,
                                    title: Self.labeled(L10n.t("歌手"), artistFilter)) { self.artistFilter = nil })
        }
        if let albumFilter {
            out.append(ActiveFilter(id: "album", name: albumFilter,
                                    title: Self.labeled(L10n.t("专辑"), albumFilter)) { self.albumFilter = nil })
        }
        return out
    }

    private static func labeled(_ label: String, _ value: String) -> String {
        String(format: L10n.t("%1$@：%2$@"), label, value)
    }

    /// 「筛选」里选着东西时胶囊下面多一行:每个条件一颗,点一下去掉那一个。只选了状态胶囊时不出这一行,那颗胶囊自己亮着、
    /// 再点一下就取消。
    private var activeFilterChips: some View {
        SettingsFlowRow(spacing: 6, centersRowItems: true) {
            ForEach(activeFilters) { LyricsManagerFilterChip(title: $0.title, onRemove: $0.clear) }
            Button(L10n.t("清除筛选"), action: resetFilters)
                .buttonStyle(.link)
                .font(.system(size: 12))
                .fixedSize()
                .padding(.leading, 4)
        }
    }

    private func resetFilters() {
        statusFilter = .all
        sourceFilter = .all
        kindFilter = .all
        artistFilter = nil
        albumFilter = nil
    }

    private func clearSearch() {
        searchCommitTask?.cancel()
        searchText = ""
        committedSearchText = ""
    }

    // MARK: - 侧栏

    /// 侧栏离窗口边缘的距离、圆角。红绿灯落在侧栏左上角那一截里。
    private static let panelInset: CGFloat = 10
    /// 按专辑分组时列表往上伸进标题行底下的距离,伸出去的这一条遮住不画(见 11 章决策 113)。
    /// 不能超过组头行里文字上方的空白(行高 56 减去文字和分隔线),不然排在最前面的组头会被切掉字。
    private static let groupedListTopTrim: CGFloat = 28
    private static let panelCornerRadius: CGFloat = 22
    private static let sidebarWidthKey = "np:lyricsManagerSidebarWidth"

    private static var storedSidebarWidth: Double {
        let value = UserDefaults.standard.double(forKey: sidebarWidthKey)
        return value > 0 ? LyricsManagerSidebarWidth.clamped(value) : LyricsManagerSidebarWidth.standard
    }

    private func persistSidebarWidth() {
        UserDefaults.standard.set(sidebarWidth, forKey: Self.sidebarWidthKey)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            sidebarHeader
            searchRow
            statusChips
            if hasPopoverFilters {
                activeFilterChips
            }
            if nowPlayingKey != nil {
                nowPlayingRow
            }
            listHeader
                // 分组时列表伸进这一行底下,这一行要盖在上层,排序菜单才点得到。
                .zIndex(1)
            songList
        }
        .padding(.horizontal, 12)
        // 列表滚到底时别把行画到侧栏圆角外面。
        .clipShape(RoundedRectangle(cornerRadius: Self.panelCornerRadius, style: .continuous))
        .settingsCardBackground(cornerRadius: Self.panelCornerRadius)
        .sheet(item: $batchImportRequest) { request in
            LyricsBatchImportSheet(folder: request.folder)
        }
        .sheet(isPresented: $showImportLibrary) {
            LyricsImportLibrarySheet()
        }
        // 设置页「歌词导入」卡、调试深链要弹的导入面板:窗口开着时收 subject,开窗那一轮读完缓存后取信箱(见 onAppear)。
        .onReceive(AppActions.shared.lyricsManagerSheetRequests) { if !pendingAutoFocus { consumeLyricsManagerSheetRequest() } }
        .confirmationDialog(
            L10n.t("确定要清空全部歌词缓存吗？"),
            isPresented: $showClearAllConfirm,
            titleVisibility: .visible
        ) {
            Button(L10n.t("清空全部缓存"), role: .destructive) {
                Task {
                    guard await store.clearAll() else { return }
                    selectedKeys.removeAll()
                    dropEditorIfEntryGone()
                }
            }
            Button(L10n.t("取消"), role: .cancel) {}
        } message: {
            // 不能写成"随时可以恢复"——快照只保留最近 3 份、库本来是空的时候压根打不出来,承诺过头比不承诺更危险。
            Text(String(format: L10n.plural("将删除全部 %d 条本地记录，包括手动编辑和从候选中采用的歌词，已导出的歌词文件也会一并删除。清空前会自动备份，可通过此菜单中的「从自动备份恢复」找回。之后播放的歌曲会重新匹配歌词", count: store.summaries.count), store.summaries.count))
        }
    }

    /// 侧栏顶上一行:左边让出红绿灯,标题和首数,右边「刷新」和「⋯」(自动匹配、占用与清理、从自动备份恢复)。
    /// 高度 32、贴着侧栏顶边,中线正好跟红绿灯对齐;这一行压在标题栏那一截(系统的拖拽区)里,只放按钮。
    private var sidebarHeader: some View {
        HStack(spacing: 8) {
            Color.clear.frame(width: 62, height: 1)
            Text(L10n.t("歌词管理"))
                .font(.system(size: 15, weight: .bold))
                .lineLimit(1)
            if store.summariesLoaded {
                Text(String(format: L10n.plural("共 %@ 首", count: store.summaries.count), store.summaries.count.formatted()))
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            // 两颗都是玻璃,同详情顶栏那一排(「⋯」同 moreMenuButton)。
            Button(action: refreshWithFeedback) {
                Text(Image(systemName: showRefreshedFeedback ? "checkmark" : "arrow.clockwise"))
            }
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
            .iconButtonName(showRefreshedFeedback ? L10n.t("已刷新") : L10n.t("刷新"))
            Menu {
                // macOS 27 的菜单默认不画 Label 的图标,要声明图标和文字都要。
                libraryMenu.labelStyle(.titleAndIcon)
            } label: {
                Text(Image(systemName: "ellipsis"))
            }
            .menuIndicator(.hidden)
            .settingsGlassMenu(help: L10n.t("更多"))
            .accessibilityLabel(L10n.t("更多"))
        }
        .font(.system(size: 14, weight: .medium))
        .frame(height: 32)
        // 「清理无效记录」的确认框挂在这一行:侧栏、List、根上各有自己的确认框,不叠在同一条修饰符链上。
        .confirmationDialog(
            String(format: L10n.plural("确定要清理 %@ 条无效记录吗？", count: pendingCleanupKeys.count), pendingCleanupKeys.count.formatted()),
            isPresented: $showCleanupConfirm,
            titleVisibility: .visible
        ) {
            Button(L10n.t("清理"), role: .destructive, action: performCleanup)
            Button(L10n.t("取消"), role: .cancel) {}
        } message: {
            if showCleanupConfirm { Text(cleanupMessage) }
        }
    }

    /// 清理确认框的正文:判据和不受影响的几类,下面列出前几条的歌名。
    private var cleanupMessage: String {
        let shown = pendingCleanupKeys.prefix(6)
        var lines = [L10n.t("这些记录无歌词，且无歌手或时长超过 20 分钟，通常为广告、播客或有声书。人工修正、标为纯音乐、已校准时间轴的记录和正在播放的歌曲不包含在内；再次播放时将重新匹配"), ""]
        // 跟列表那一行同样的歌名、歌手:要清理的多半没有键里的歌手,只列歌名分不出是哪一条。
        for key in shown {
            let name = writingDisplayName(key)
            lines.append(name.isEmpty ? key : name)
        }
        if pendingCleanupKeys.count > shown.count {
            lines.append(String(format: L10n.t("还有 %@ 条"), (pendingCleanupKeys.count - shown.count).formatted()))
        }
        if cleanupTakesBackup { lines += ["", L10n.t("删除前会自动备份，可在「⋯」菜单中恢复")] }
        return lines.joined(separator: "\n")
    }

    /// 清理这几条之前会不会先自动备份。
    private var cleanupTakesBackup: Bool {
        !pendingCleanupKeys.isEmpty && store.deletionTakesSnapshot(count: pendingCleanupKeys.count)
    }

    private func performCleanup() {
        // 确认框开着期间可能有一条刚补到歌词、或者成了正在放的那首:按此刻的判据再筛一遍,只删仍然无效的。
        let victims = Set(pendingCleanupKeys).intersection(cleanupKeys)
        guard !victims.isEmpty else { return }
        let promised = cleanupTakesBackup
        Task {
            await store.delete(keys: victims, snapshot: promised)
            selectedKeys.subtract(victims)
            dropEditorIfEntryGone()
        }
    }

    private var searchRow: some View {
        HStack(spacing: 8) {
            searchField
            filterButton
        }
    }

    /// 搜索框。边打边筛:停手 150 毫秒才真的过滤一次(commitSearch),删空立刻回到全量列表;Esc 清空,⌘F 聚焦。
    private var searchField: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(L10n.t("搜索歌手/歌名/专辑"), text: $searchText)
                .namedForAccessibility(L10n.t("搜索歌手/歌名/专辑"))
                .textFieldStyle(.plain)
                .focused($searchFieldFocused)
                .onSubmit(commitSearch)
                .onExitCommand(perform: clearSearch)
            if !searchText.isEmpty {
                Button(action: clearSearch) {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.glassIcon())
                .foregroundStyle(.tertiary)
                .iconButtonName(L10n.t("清空搜索"))
            } else if !searchFieldFocused {
                Text(verbatim: "⌘F")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10)
        .frame(height: 32)
        // 玻璃底同设置窗侧栏的搜索框。
        .settingsSearchFieldBackground(cornerRadius: 10)
        .overlay(shape.strokeBorder(searchFieldFocused ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1.5))
        .animation(.easeOut(duration: 0.12), value: searchFieldFocused)
        .onChange(of: searchText) { _, newValue in
            searchCommitTask?.cancel()
            if LyricsManagerSearch.query(newValue).isEmpty && !committedSearchText.isEmpty {
                committedSearchText = ""
                return
            }
            searchCommitTask = Task {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                commitSearch()
            }
        }
    }

    /// 「筛选」:歌词类型和来源、歌手、专辑收在这里,状态胶囊都在下面那一行(见 11 章决策 73、77、80)。
    /// 选了东西按钮上标一个点。
    private var filterButton: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button {
            showFilterPopover.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "line.3.horizontal.decrease")
                Text(L10n.t("筛选"))
                if hasPopoverFilters {
                    Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                }
            }
            .font(.system(size: 12.5, weight: .medium))
            .padding(.horizontal, 11)
            .frame(height: 32)
            .background(shape.fill(hasPopoverFilters ? Color.accentColor.opacity(0.14) : Color.clear))
            .contentShape(shape)
        }
        // 玻璃底、圆角同左边的搜索框;悬停 / 按下 / 筛选面板开着三态。
        .buttonStyle(SettingsGlassHoverButtonStyle(isOpen: showFilterPopover, cornerRadius: 10))
        .settingsCardBackground(cornerRadius: 10)
        .fixedSize()
        .popover(isPresented: $showFilterPopover, arrowEdge: .bottom) { filterPopover }
    }

    private var filterPopover: some View {
        let kinds = kindCounts
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                filterLabel(L10n.t("歌词类型"))
                SettingsFlowRow(spacing: 6) {
                    ForEach(KindFilter.choices, id: \.self) { kind in
                        Button {
                            kindFilter = kindFilter == .only(kind) ? .all : .only(kind)
                        } label: {
                            LyricsManagerChip(title: kind.label, count: (kinds[kind] ?? 0) > 0 ? kinds[kind] : nil,
                                              selected: kindFilter == .only(kind))
                        }
                        .lyricsManagerChipButton(selected: kindFilter == .only(kind))
                    }
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    filterLabel(L10n.t("来源"))
                    sourceChip
                }
                GridRow {
                    filterLabel(L10n.t("歌手"))
                    artistChip
                }
                GridRow {
                    filterLabel(L10n.t("专辑"))
                    albumChip
                }
            }
            if hasActiveFilters {
                Button(L10n.t("清除筛选"), action: resetFilters)
                    .buttonStyle(.link)
            }
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
    }

    private func filterLabel(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
    }

    /// 侧栏那一行状态胶囊的顺序,LyricsManagerStatus 的每一档都在(见 11 章决策 80)。
    private static let statusOrder: [LyricsManagerStatus] = [.all, .missing, .instrumental, .adjusted, .lowConfidence]

    /// 状态胶囊,一次只看一类,再点一下回到「全部」。
    private var statusChips: some View {
        let counts = statusCounts
        return SettingsFlowRow(spacing: 6) {
            ForEach(Self.statusOrder, id: \.self) { statusChip($0, count: counts[$0]) }
        }
        // 选中底换档时淡入淡出。只挂在这一排里面:改 statusFilter 也会重筛下面的列表,列表那边不跟着动画。
        .animation(.easeOut(duration: 0.15), value: statusFilter)
    }

    private static func statusTitle(_ status: LyricsManagerStatus) -> String {
        switch status {
        case .all: return L10n.t("全部")
        case .missing: return L10n.t("歌词缺失")
        case .instrumental: return L10n.t("纯音乐")
        case .adjusted: return L10n.t("手动调整")
        case .lowConfidence: return L10n.t("低可信")
        }
    }

    private func statusChip(_ status: LyricsManagerStatus, count: Int?) -> some View {
        Button {
            statusFilter = statusFilter == status ? .all : status
        } label: {
            // 快照还没读好时不标数(不写 0),见 store.summariesLoaded。
            LyricsManagerChip(title: Self.statusTitle(status),
                              count: store.summariesLoaded && ((count ?? 0) > 0 || status == .all) ? count : nil,
                              selected: statusFilter == status)
        }
        .lyricsManagerChipButton(selected: statusFilter == status)
        .help(Self.statusHelp(status))
    }

    private static func statusHelp(_ status: LyricsManagerStatus) -> String {
        switch status {
        case .adjusted: return L10n.t("改过歌词或调过时间轴偏移的歌曲")
        case .lowConfidence: return L10n.t("自动匹配只得 1 分的歌词")
        case .all, .missing, .instrumental: return ""
        }
    }

    private var sourceChip: some View {
        Button {
            showSourcePicker.toggle()
        } label: {
            LyricsManagerMenuChip(title: sourceFilter.label, active: sourceFilter != .all)
        }
        .lyricsManagerChipButton(isOpen: showSourcePicker)
        .popover(isPresented: $showSourcePicker, arrowEdge: .bottom) {
            let options = SourceFilter.options(extraSources: store.extraSources).filter { $0 != .all }
            LyricsManagerOptionList(
                allTitle: L10n.t("全部来源"),
                allCount: store.summaries.count,
                options: options.map { .init(id: $0.id, title: $0.label, count: sourceCount($0)) },
                selectedID: sourceFilter == .all ? nil : sourceFilter.id, searchable: false
            ) { id in
                sourceFilter = options.first { $0.id == id } ?? .all
            }
        }
    }

    private func sourceCount(_ filter: SourceFilter) -> Int {
        switch filter {
        case .all: return store.summaries.count
        case .none: return store.sourceCounts[""] ?? 0
        case let .named(source): return store.sourceCounts[source] ?? 0
        }
    }

    private var artistChip: some View {
        Button {
            showArtistPicker.toggle()
        } label: {
            LyricsManagerMenuChip(title: artistFilter ?? L10n.t("全部歌手"), active: artistFilter != nil)
        }
        .lyricsManagerChipButton(isOpen: showArtistPicker)
        .popover(isPresented: $showArtistPicker, arrowEdge: .bottom) {
            LyricsManagerOptionList(
                allTitle: L10n.t("全部歌手"),
                allCount: store.summaries.count,
                options: store.distinctArtists.map { .init(id: $0.title, title: $0.title, count: $0.count) },
                selectedID: artistFilter, searchable: true
            ) {
                artistFilter = $0
                dropAlbumOfOtherArtist()
            }
        }
    }

    /// 「专辑」那张表列哪些:没选歌手时是全库的,选了就只列这位歌手的,首数也只数他的。整库过一遍,按歌手和列表那一版缓存。
    private var albumOptions: [LyricsManagerFacet] {
        guard let artistFilter else { return store.distinctAlbums }
        let artist = toSimplified(artistFilter).lowercased()
        let generation = store.summariesGeneration
        if let cached = filteredCache.artistAlbums, cached.artist == artist, cached.generation == generation { return cached.albums }
        let start = CFAbsoluteTimeGetCurrent()
        let albums = LyricsManagerFacet.tally(store.summaries.lazy.filter { $0.normPrimaryArtist == artist }.map(\.normAlbum),
                                              titles: store.albumDisplayMap)
        filteredCache.artistAlbums = (artist, generation, albums)
        LyricsManagerBaseline.logArtistAlbums(count: albums.count, elapsedMS: LyricsManagerBaseline.ms(since: start))
        return albums
    }

    /// 换了歌手,原来选的专辑不是这位歌手的就回到「全部专辑」,不然两样凑在一起一首都没有。
    private func dropAlbumOfOtherArtist() {
        guard artistFilter != nil, let albumFilter else { return }
        let album = toSimplified(albumFilter).lowercased()
        if !albumOptions.contains(where: { $0.key == album }) { self.albumFilter = nil }
    }

    private var albumChip: some View {
        Button {
            showAlbumPicker.toggle()
        } label: {
            LyricsManagerMenuChip(title: albumFilter ?? L10n.t("全部专辑"), active: albumFilter != nil)
        }
        .lyricsManagerChipButton(isOpen: showAlbumPicker)
        .popover(isPresented: $showAlbumPicker, arrowEdge: .bottom) {
            LyricsManagerOptionList(
                allTitle: L10n.t("全部专辑"),
                allCount: artistFilter.map { name in store.distinctArtists.first { $0.title == name }?.count ?? 0 }
                    ?? store.summaries.count,
                options: albumOptions.map { .init(id: $0.title, title: $0.title, count: $0.count) },
                selectedID: albumFilter, searchable: true
            ) { albumFilter = $0 }
        }
    }

    private var nowPlayingRow: some View {
        let playback = PlaybackCoordinator.shared
        // 播放器没往系统里报封面(洛雪放咪咕源的歌)时,用列表里这一首那条的封面。
        return LyricsManagerNowPlayingRow(
            artwork: nowPlaying.artwork, coverURL: nowPlayingKey.flatMap { store.summary(forKey: $0)?.coverURL },
            title: playback.title, artist: nowPlaying.displayArtist,
            onLocate: { locateNowPlaying() })
    }

    /// 「定位」:这首被搜索或筛选挡住时先清掉,再跳过去。
    private func locateNowPlaying() {
        guard let key = nowPlayingKey else { return }
        guard sortedFiltered.contains(where: { $0.key == key }) else {
            resetFilters()
            clearSearch()
            // 等这一拍的筛选生效、列表换成全量之后再定位。
            DispatchQueue.main.async { focusCurrentlyPlaying() }
            return
        }
        focusCurrentlyPlaying()
    }

    /// 正在播的这首在缓存里的条目 key:EnrichCacheReader.resolvedKey(精确 → 旧规则 → 宽松,跟悬浮窗读歌词同一套),
    /// 还没有条目时是 EnrichCacheKeys.normalizedKey(引擎马上按它新建,占位行也用它)。
    static func nowPlayingEntryKey(_ playback: PlaybackCoordinator) -> String {
        EnrichCacheReader.resolvedKey(artist: playback.artist, title: playback.title, album: playback.album)
            ?? EnrichCacheKeys.normalizedKey(artist: playback.artist, title: playback.title, album: playback.album)
    }

    /// 正在放的这首在列表里对应哪一条:跟 focusCurrentlyPlaying 同一套候选(归一化 key、原样拼的 key、各自的宽松 key),
    /// 占位行也算。换歌、列表重读、占位行变了之后各算一次,不在 body 里现算。
    private func refreshNowPlayingKey() {
        let playback = PlaybackCoordinator.shared
        guard !playback.artist.isEmpty || !playback.title.isEmpty else {
            if nowPlayingKey != nil { nowPlayingKey = nil }
            return
        }
        let normalizedKey = Self.nowPlayingEntryKey(playback)
        let rawKey = "\(playback.artist)|\(playback.title)|\(playback.album)"
        let candidates = normalizedKey == rawKey ? [normalizedKey] : [normalizedKey, rawKey]
        let resolved: String?
        if let placeholder = placeholderSummary, candidates.contains(placeholder.key) {
            resolved = placeholder.key
        } else if let exact = candidates.first(where: { candidate in
            store.summary(forKey: candidate) != nil
        }) {
            resolved = exact
        } else {
            resolved = candidates.lazy.compactMap({ store.key(matchingLoose: $0) }).first
        }
        if resolved != nowPlayingKey { nowPlayingKey = resolved }
    }

    /// 列表上面那一行:在看哪一类、几首(在搜时是「找到 N 首」),多选时「已选 N 首」,右边是排序 / 分组。
    private var listHeader: some View {
        HStack(spacing: 6) {
            Text(listTitle)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
            if committedSearchText.isEmpty, store.summariesLoaded {
                Text(selectableFiltered.count.formatted())
                    .font(.system(size: 13))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            let picked = selectedVisibleCount
            if picked > 1 {
                Text(String(format: L10n.t("已选 %@ 首"), picked.formatted()))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
            }
            if showDeletedFeedback {
                Label(L10n.t("已删除"), systemImage: "checkmark")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            sortMenu
        }
        .padding(.top, 2)
        .padding(.horizontal, 4)
    }

    private var listTitle: String {
        switch LyricsManagerListHeading.of(searching: !committedSearchText.isEmpty, popoverFilters: hasPopoverFilters,
                                           status: statusFilter) {
        case .found: return String(format: L10n.t("找到 %@ 首"), selectableFiltered.count.formatted())
        case .filtered: return L10n.t("筛选结果")
        case .status: return Self.statusTitle(statusFilter)
        case .all: return L10n.t("全部歌曲")
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker(L10n.t("分组"), selection: $groupByAlbum) {
                Text(L10n.t("不分组")).tag(false)
                Text(L10n.t("按专辑分组")).tag(true)
            }
            .pickerStyle(.inline)
            Picker(L10n.t("排序"), selection: $sortOption) {
                ForEach(LyricsSortOption.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 3) {
                Text(sortsByRelevance ? L10n.t("按相关度") : sortOption.title)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
        }
        // 菜单里是两组内嵌的单选(分组、排序),要系统菜单;外面套玻璃胶囊,同菜单栏面板的 PanelGlassMenuPicker。
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 10)
        .frame(height: 24)
        .settingsGlassMenuCapsule()
        .help(sortsByRelevance ? L10n.t("搜索时默认按相关度排序：歌名开头匹配的优先，其次是歌名、歌手、专辑中匹配的") : "")
    }

    /// 列表报上来的选中。编辑里有没保存的改动时,点别的歌先问一句(保存 / 不保存 / 取消),这时选中先不换,列表退回原来那几首。
    private func listSelectionChanged(_ keys: Set<String>) {
        guard keys != selectedKeys else { return }
        // 点回正在编辑的那一首不算换歌,不问。
        if isEditorDirty, editingKey.map({ keys != [$0] }) ?? true {
            pendingSelection = keys
            showUnsavedEditAlert = true
            // 这时还在列表那一次赋值的发布当中(@Published 在赋值之前发),当场改回去会被那次赋值盖掉,推到下一拍。
            DispatchQueue.main.async {
                if listSelection.keys != selectedKeys { listSelection.keys = selectedKeys }
            }
            return
        }
        preloadDetail(for: keys)
        selectedKeys = keys
    }

    /// 选中要换成另一首单独的歌时,在改 `selectedKeys` 之前先把它的详情载好,两样同一拍交给 SwiftUI,详情页按新歌只画一轮;
    /// 详情页 `onChange(of: key)` 见到 `editingKey` 已经是它就不再重载。必须在有没保存修改的拦截之后调(见 11 章决策 172)。
    /// 点回的正是还在编辑的那首(搜索把它筛掉、选中空了又点回来)时同详情页 `onAppear`:有没保存的改动就原样留着缓冲,
    /// 没有就重载、留在编辑里(见 11 章决策 180)。
    private func preloadDetail(for keys: Set<String>) {
        guard keys.count == 1, let key = keys.first, key != singleSelectedKey, store.summary(forKey: key) != nil else { return }
        if editingKey == key, isEditorDirty { return }
        store.dismissEditError()
        if editingKey != key { endEditing() }
        loadDetail(key: key)
    }

    /// 强调色跟着选中和键盘焦点走:列表没焦点时选中行是灰底,照常彩色。
    private func refreshListEmphasis() {
        listEmphasis.update(windowFrame.listHasKeyFocus ? selectedKeys : [])
    }

    /// 列表各行读的那份正在播放(见 SongListNowPlaying),跟 nowPlayingKey 和播放器给的封面对齐。
    private func syncListNowPlaying() {
        listNowPlaying.update(key: nowPlayingKey, artwork: nowPlaying.artwork, engineNotRunning: nowPlaying.engineNotRunning)
    }

    /// 选中这一首;编辑里有没保存的改动、要换到别的歌时先问一句,问的时候返回 false(这一下的动作不做)。
    private func select(_ key: String) -> Bool {
        if isEditorDirty, editingKey != key {
            pendingSelection = [key]
            showUnsavedEditAlert = true
            return false
        }
        preloadDetail(for: [key])
        selectedKeys = [key]
        return true
    }

    private var songList: some View {
        LyricsManagerSongTable(
            entries: groupByAlbum ? .grouped(albumEntries) : .flat(sortedFiltered),
            query: committedSearchText,
            pins: pins.pins,
            albumDisplayMap: store.albumDisplayMap,
            language: languageSettings.appLanguage,
            emphasis: listEmphasis,
            nowPlaying: listNowPlaying,
            selection: listSelection,
            controller: songTable,
            scrollerTopInset: groupByAlbum ? Self.groupedListTopTrim : 0,
            // 菜单只用参数 keys,一个字都不能读 selectedKeys:右键点空白处时 keys 是空集(即使当前有选中项),读
            // selectedKeys 就会变成"右键点空白 → 菜单显示『删除 8 条』 → 删掉 8 条根本不在右键位置的条目"。空白处只给「全选」。
            // 右键点没选中的行时选中先跟过去、keys 是那一行(有没保存的修改时选中不动、keys 仍是那一行),点在选中区内任一行
            // keys 是整个选区。
            menu: { keys in listMenu(keys) },
            rightClickMovesSelection: { !isEditorDirty })
        // 分组时第一行是组头,行里上方那一截是组跟组之间的间隔,排在最前面时用不上:列表往上伸进标题行底下,把它藏起来,
        // 伸出去的这一条不画,往下滚时行照旧在原来的上沿切掉。滚动条从缩回后的上沿开始(scrollerTopInset,见 11 章决策 113、132)。
        .padding(.top, groupByAlbum ? -Self.groupedListTopTrim : 0)
        // 裁到缩回后的外框(就是原来列表的位置),伸出去的那一条不画。
        .clipped()
        // 首次开窗、summaries 还没任何内容时叠一个"正在加载"提示,不让空 List 看着像一片白屏。
        // 用 .overlay 而不是拿 if/else 把 List 整个换掉:下面 .onAppear(真正触发 reload() 的地方)要挂在一直存在的 List 上。
        .overlay {
            if store.isLoading {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.t("正在加载…"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else if store.unreadable != nil || sortedFiltered.isEmpty {
                // 「正在搜索」占位行也过同一套筛选,被挡住时列表照样是空的,别因为有占位行就不出这一页。
                emptyListState
                    .task(id: libraryMatchesToken) { await countLibraryMatches() }
            }
        }
        // 筛选条件一变就把选中项收敛到当前可见集合。用 formIntersection 而不是
        // 无条件清空:用户只是微调搜索词时保住已有选择更符合预期。
        .onChange(of: filterToken) { _, _ in
            selectedKeys.formIntersection(Set(filtered.map(\.key)))
        }
        // 换分组、换排序之后每一行的位置都变了,滚回选中的那一首(见 11 章决策 75)。
        .onChange(of: groupByAlbum) { _, _ in revealSelection() }
        .onChange(of: pendingListReveal) { _, key in
            guard let key else { return }
            pendingListReveal = nil
            centerListRow(key)
        }
        .onChange(of: sortOption) { _, _ in revealSelection() }
        .onReceive(NotificationCenter.default.publisher(for: DebugDeepLinks.managerListNotification)) { note in
            runDebugListOp(note.object as? String ?? "")
        }
        .onReceive(listSelection.$keys) { keys in listSelectionChanged(keys) }
        // lyrimuse://lyrics-manager/song-versions:窗口已经开着时收 subject;开窗那一轮(pendingAutoFocus 还没放下)缓存可能还是空的,
        // 留给下面 onAppear 读完缓存、自动定位之后取信箱。
        .onReceive(AppActions.shared.songVersionsRequests) { if !pendingAutoFocus { consumeSongVersionsRequest() } }
        .onChange(of: selectedKeys) { _, keys in
            // 代码里改的选中写给表格,表格按 key 换算成行号当场对上(屏幕外的行也是)。
            if listSelection.keys != keys { listSelection.keys = keys }
            if let echo = batchEcho, echo.selection != keys { dropBatchEcho() }
            refreshListEmphasis()
        }
        .onChange(of: windowFrame.listHasKeyFocus) { _, _ in refreshListEmphasis() }
        // 菜单、快捷键、灵动岛改了单曲偏移:详情页的输入框跟着刷新,不然这时回车会把旧值写回去。
        .onChange(of: offsets.revision) { _, _ in refreshShownOffset() }
        .onChange(of: nowPlayingKey, initial: true) { _, _ in syncListNowPlaying() }
        .onChange(of: nowPlaying.artwork) { _, _ in syncListNowPlaying() }
        .onChange(of: nowPlaying.engineNotRunning) { _, _ in syncListNowPlaying() }
        // 删除确认弹窗挂在 List 上——不能挂在 detailView 里(多选时右侧渲染的是批量
        // 面板、detailView 根本不在视图树里,置 isPresented 会静默无效),也故意不跟
        // 「清空全部缓存」那个弹窗挂在同一条修饰符链上:SwiftUI 对同一条链上叠加
        // 多个同类型呈现修饰符历史上有互相顶掉的问题。List 在侧栏里始终存在、生命周期稳定。
        // title/actions/message 一律只读 pendingDeleteKeys 这份快照,不读 selectedKeys。
        .confirmationDialog(
            batchDeleteTitle,
            isPresented: $showBatchDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button(
                pendingDeleteKeys.count == 1
                    ? L10n.t("删除")
                    : String(format: L10n.t("删除 %@ 条"), "\(pendingDeleteKeys.count)"),
                role: .destructive
            ) {
                performPendingDelete()
            }
            Button(L10n.t("取消"), role: .cancel) {}
        } message: {
            // 同「重新匹配整个歌词库」那处:只在确认框开着时算。
            if showBatchDeleteConfirm { Text(batchDeleteMessage) }
        }
        .onAppear {
            refreshListEmphasis()
            // reload 必须先于定位——刚打开窗口时 summaries 可能还是上次
            // 关闭时的旧内容(或空的),定位逻辑要按最新磁盘内容匹配当前
            // 播放的这首歌。reload() 是 async(读文件+解析在后台线程,避免
            // 缓存文件变大之后开窗卡顿),这里用 Task 包一层、await 完了再定位。
            // 按指纹读:列表轮询的 `.task(id: windowSurface.isVisible)` 开窗同一刻也起一次读盘,搭它的车;显式读会等它读完
            // 再整份读一遍,开窗白付一次几秒的整份解析(见 11 章决策 164)。快照放掉了(关窗 5 秒后)照样整份读。
            Task {
                await store.reload(onlyIfChanged: true)
                // 跟 pendingAutoFocus 那道闸分开:占位行每次开窗/回到前台都要
                // 重新核对(不像自动定位只做一次)——收起来的旧占位行可能早就
                // 该顶替成真实条目了,也可能换了首新歌还在搜。
                refreshPlaceholder()
                refreshNowPlayingKey()
                guard pendingAutoFocus else {
                    consumeSongVersionsRequest()
                    consumeLyricsManagerSheetRequest()
                    return
                }
                pendingAutoFocus = false
                await windowFrame.waitUntilListReady(minRows: sortedFiltered.count)
                // 只把详情换成正在放的这首,列表停在顶上:滚到它那一行要点「正在播放」那一行的「定位」(见 11 章决策 64)。
                // 带着没保存的修改关窗再开:详情留在正在改的那首,不换(换就是一开窗先弹「是否保存」)。
                if !isEditorDirty { focusCurrentlyPlaying(scroll: false) }
                // 开窗时 AppKit 把键盘焦点给第一个输入框(搜索框),交给列表:方向键直接换歌,⌘F 再去搜索。
                DispatchQueue.main.async { windowFrame.focusList() }
                // 链接带的条目排在自动定位之后,不被正在放的那首顶掉。
                consumeSongVersionsRequest()
                consumeLyricsManagerSheetRequest()
            }
        }
        // 自动匹配的进度卡、写入失败的红字挂在列表底下,列表的最后几行能滚到它们上面。
        .safeAreaInset(edge: .bottom, spacing: 0) {
            sidebarFooter
        }
    }

    /// 列表的右键菜单:空白处是「全选」,一首是这首的全部操作,几首是批量能做的那几样。
    private func listMenu(_ keys: Set<String>) -> [LyricsManagerListMenuItem] {
        // orderedVisibleKeys 已经把「正在搜索」占位行排除在外:右键点的全是占位行时菜单是空的。
        let visible = orderedVisibleKeys(keys)
        if keys.isEmpty {
            guard !selectableFiltered.isEmpty else { return [] }
            return [.action(String(format: L10n.t("全选 %@ 首"), selectableFiltered.count.formatted()), symbol: "checklist") {
                listSelectionChanged(Set(selectableFiltered.map(\.key)))
            }]
        } else if visible.count == 1, let summary = store.summary(forKey: visible[0]) {
            return singleItemMenu(summary)
        } else if !visible.isEmpty {
            return multiItemMenu(visible)
        }
        return []
    }

    /// 一首歌能做的事(右键菜单)。
    private func singleItemMenu(_ summary: EnrichCacheStore.Summary) -> [LyricsManagerListMenuItem] {
        // 正在编辑的这首跟详情页那两颗按钮一样点不了:换回来的词会整个重载编辑缓冲。别的歌走 select(),有没保存的改动先问。
        let editingThis = editMode != .preview && editingKey == summary.key
        var items: [LyricsManagerListMenuItem] = [
            .action(L10n.t("搜索候选歌词"), symbol: "magnifyingglass", enabled: !(rematchRunningKey != nil || editingThis)) { openSearch(for: summary.key) },
            .action(L10n.t("重新自动匹配"), symbol: "wand.and.stars", enabled: !(rematchBlocked || editingThis)) { startRematch(for: summary.key) },
        ]
        if summary.hasDecision {
            items.append(.action(L10n.t("解析决策"), symbol: "list.number") { openDecision(for: summary.key) })
        }
        items.append(.separator)
        // 纯音乐标记同样:保存修改时引擎见到有词就撤掉标记,编辑中标上的会在保存那一下静默没了。
        if summary.isInstrumental {
            items.append(.action(L10n.t("取消纯音乐标记"), symbol: "pianokeys.inverse", enabled: !editingThis) {
                Task { await setInstrumental(summary.key, false) }
            })
        } else {
            items.append(.action(L10n.t("标为纯音乐"), symbol: "pianokeys", enabled: !editingThis) {
                Task { await setInstrumental(summary.key, true) }
            })
        }
        items.append(.action(L10n.t("拷贝歌名与歌手"), symbol: "doc.on.doc") { copySongName(summary) })
        if summary.hasLyrics {
            items.append(.action(L10n.t("在访达中显示歌词文件"), symbol: "folder") { revealLyricsFile(summary.key) })
            items.append(.action(L10n.t("在外部编辑器中编辑歌词"), symbol: "square.and.pencil") {
                LyricsExternalEditor.shared.open(artist: summary.artist, title: summary.shownTitle, album: summary.album, key: summary.key)
            })
        }
        items.append(.separator)
        // 跟批量删除、⌘⌫ 走同一条 requestDelete → 侧栏那个确认弹窗的路径:只留一处弹窗,文案/统计/快照逻辑不会两处漂移。
        items.append(.action(L10n.t("删除本地记录…"), symbol: "trash") { requestDelete([summary.key]) })
        return items
    }

    /// 选了几首时能做的事:自动匹配其中没词的、标为纯音乐、删除。
    private func multiItemMenu(_ keys: [String]) -> [LyricsManagerListMenuItem] {
        let picked = Set(keys)
        let retryable = store.summaries.filter { picked.contains($0.key) && EnrichCacheStore.isFillSweepRetryable($0) }
            .map(\.key)
        var items: [LyricsManagerListMenuItem] = []
        if !retryable.isEmpty {
            items.append(.action(String(format: L10n.t("重新自动匹配选中的 %@ 首"), retryable.count.formatted()), symbol: "wand.and.stars",
                                 enabled: !(fillSweepStatus?.running == true || fillSweepPending)) {
                requestFillSweep(retryable)
            })
        }
        items.append(.action(L10n.t("全部标为纯音乐"), symbol: "pianokeys", enabled: !(markingInstrumental || editingAny(keys))) { markInstrumental(keys) })
        items.append(.separator)
        items.append(.action(String(format: L10n.plural("删除选中的 %@ 条…", count: keys.count), keys.count.formatted()), symbol: "trash") {
            requestDelete(picked)
        })
        return items
    }

    /// 「重新自动匹配」点不了的时候:一首正在匹配,或者自动匹配 / 全量扫库在跑(引擎那时不接)。
    private var rematchBlocked: Bool {
        rematchRunningKey != nil || rematchActivity.isRunning || fillSweepStatus?.running == true || fillSweepPending
    }

    private func openSearch(for key: String) {
        guard select(key), let summary = store.summary(forKey: key) else { return }
        openSearchWindow(summary)
    }

    /// 「搜索候选歌词」开「搜索歌词…」独立窗口,搜这一首(不一定是正在放的那首),跟悬浮窗 ⚙、歌词窗口那几个入口同一扇
    /// (见 11 章决策 131)。打开那一刻拍下歌名、歌手、专辑和时长,窗口开着期间不随列表重读改动(见 11 章决策 92)。
    private func openSearchWindow(_ summary: EnrichCacheStore.Summary) {
        AppActions.shared.openLyricsSearch(for: LyricsSearchTarget(summary: summary))
    }

    /// 「⋯」里的「导入歌词文件…」、把文件拖到详情页:开这首的「搜索歌词…」窗口,文件交给它导入(没给文件时窗口弹选文件框),
    /// 在那边预览、采用。先放请求再开窗:窗口正开着别的歌时,换到这首才取走。
    private func importLyricsFiles(_ urls: [URL], _ summary: EnrichCacheStore.Summary) {
        AppActions.shared.requestLyricsImport(key: summary.key, urls: urls)
        openSearchWindow(summary)
    }

    /// 窗口关掉时放下挂在这扇窗上的面板、确认框和浮层。关窗只拆掉面板(sheet 照调 onDismiss),绑定的状态不会置回 false;
    /// @State 跨关窗存活,下次开窗它们会自己再弹出来,决策面板那时内容已被 onDismiss 清空,只剩「无法读取」。
    /// 新加挂在窗上的 .sheet / .confirmationDialog / .alert / .popover 要在这里放下(selftest lyrics-manager 组守着)。
    /// 待删 / 待清理清单不清:确认框关闭动画里还在读。见 11 章决策 167
    private func dismissWindowPresentations() {
        showDecisionSheet = false
        decisionSlots = nil
        showSongVersions = false
        songVersionsShowEvidence = false
        songVersionsCompare = nil
        batchImportRequest = nil
        showImportLibrary = false
        showClearAllConfirm = false
        showCleanupConfirm = false
        showBatchDeleteConfirm = false
        showClearOffsetsConfirm = false
        confirmFullScan = false
        showClearRadioOffsetsConfirm = false
        showRestoreSnapshotConfirm = false
        restoreSnapshotResult = nil
        showDiscardEditConfirm = false
        showUnsavedEditAlert = false
        confirmManualConflict = false
        showFilterPopover = false
        showSourcePicker = false
        showArtistPicker = false
        showAlbumPicker = false
        writeback.cancel()
        writeback.failure = nil
    }

    private func openDecision(for key: String) {
        guard select(key) else { return }
        presentDecision(for: key)
    }

    /// 完整结构懒解码:只在打开弹窗这一刻按 key 解(见 Summary.hasDecision 注释)。两槽:latest=最近一次评估,
    /// applied=当前歌词的出处(分槽语义见 lyrimuse-engine/decision.go;老条目只有前者,弹窗 init 里自己退化)。
    private func presentDecision(for key: String) {
        decisionSlots = DecisionSlots(key: key, latest: store.decodedDecision(for: key),
                                      applied: store.decodedAppliedDecision(for: key))
        showDecisionSheet = true
    }

    private func startRematch(for key: String) {
        guard select(key) else { return }
        Task { await runRematch(key: key) }
    }

    private func copySongName(_ summary: EnrichCacheStore.Summary) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("\(summary.shownTitle) - \(summary.shownArtist)", forType: .string)
    }

    private func revealLyricsFile(_ key: String) {
        guard let url = store.lyricsFileURL(forKey: key) else {
            NSSound.beep()
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func requestFillSweep(_ keys: [String]) {
        if LyricsFillSweep.request(keys: keys) { fillSweepPending = true; fillSweepPendingIsFull = false }
    }

    /// 选中的里有正在编辑、还没退出编辑的那首:不能批量标纯音乐(保存修改会把标记撤掉,见 singleItemMenu)。
    private func editingAny(_ keys: [String]) -> Bool {
        guard editMode != .preview, let editingKey else { return false }
        return keys.contains(editingKey)
    }

    /// 多选「全部标为纯音乐」(面板按钮、列表右键):带 undoable 一次写回,引擎给了 undo_id 就在面板按钮行下面说一句、带「撤销」。
    /// 等待期间选中变了就不说。
    private func markInstrumental(_ keys: [String]) {
        markingInstrumental = true
        let selection = selectedKeys
        Task {
            let result = await store.setInstrumental(keys: keys, true, undoable: true)
            markingInstrumental = false
            guard result.ok, let id = result.undoID, selectedKeys == selection else { return }
            showBatchEcho(selection: selection,
                          text: String(format: L10n.plural("已标为纯音乐 %@ 首", count: keys.count), keys.count.formatted()),
                          undoID: id)
        }
    }

    /// 多选面板按钮行下面说一句;给了 `undoID` 就带「撤销」、停 offerSeconds,不带的停 2.5 秒。上一条和它的「撤销」收掉。
    private func showBatchEcho(selection: Set<String>, text: String, ok: Bool = true, undoID: String? = nil) {
        batchEchoGeneration += 1
        let generation = batchEchoGeneration
        batchUndoID = undoID
        withAnimation { batchEcho = BatchEcho(selection: selection, text: text, ok: ok) }
        Task {
            try? await Task.sleep(for: .seconds(undoID != nil ? LyricsEditUndo.offerSeconds : 2.5))
            guard generation == batchEchoGeneration, !batchUndoing else { return }
            batchUndoID = nil
            withAnimation { batchEcho = nil }
        }
    }

    private func dropBatchEcho() {
        batchEchoGeneration += 1
        batchUndoID = nil
        batchEcho = nil
    }

    /// 多选那一笔的「撤销」:几首一起放回;有一首在那之后被动过,引擎整笔拒绝、一首不改(11 章决策 178)。成功说「已撤销」,失败说原因。
    private func undoBatchInstrumental() async {
        guard let id = batchUndoID, let selection = batchEcho?.selection, !batchUndoing else { return }
        batchUndoing = true
        let result = await store.undoEdit(undoID: id)
        batchUndoing = false
        guard batchUndoID == id else { return }
        guard result.ok else {
            showBatchEcho(selection: selection, text: LyricsEditUndo.failureText(result, batch: true), ok: false)
            return
        }
        showBatchEcho(selection: selection, text: L10n.t("已撤销"))
    }

    /// 多选面板按钮行下面那一行:选中还是标的那一批时才显示。
    @ViewBuilder
    private var batchEchoRow: some View {
        if let echo = batchEcho, echo.selection == selectedKeys {
            HStack(spacing: 8) {
                Label(echo.text, systemImage: echo.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(echo.ok ? Color.secondary : Color.orange)
                if batchUndoID != nil {
                    LyricsEditUndoButton(disabled: batchUndoing || markingInstrumental) {
                        Task { await undoBatchInstrumental() }
                    }
                }
            }
            .padding(.top, 12)
        }
    }

    /// 侧栏底部:自动匹配的进度卡,写入失败时的红字。
    private var sidebarFooter: some View {
        VStack(spacing: 8) {
            if let phase = sweepPhase {
                LyricsManagerSweepCard(
                    phase: phase,
                    listingMissing: statusFilter == .missing,
                    fallbackSecondsPerTrack: fillSweepStatus?.isFullScan == true
                        ? fullScanFallbackSecondsPerTrack
                        : FillSweepProgressText.fillSecondsPerTrack(gapSecs: FeatureSettingsStore.shared.lyricsSweepGapSecs),
                    onStop: { LyricsFillSweep.requestCancel() })
            }
            // store.lastError 跟选中状态无关、永远有地方显示:批量删完选中清空、右侧变回空占位时,
            // 「写入本地记录文件失败」这类错误没有别的宿主。
            if let error = store.footerError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.red.opacity(0.08)))
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 12)
    }

    /// 进度卡此刻该说什么:点了之后、引擎接手之前;跑着;刚跑完的几秒(全量那一轮的收尾不在这里说,设置页那一行有)。
    private var sweepPhase: LyricsManagerSweepCard.Phase? {
        if fillSweepPending { return .preparing(full: fillSweepPendingIsFull) }
        guard let status = fillSweepStatus else { return nil }
        if status.running { return .running(status) }
        if let finished = status.finishedAt, !status.isFullScan, dismissedSweepReceipt != finished,
           status.done > 0 || status.isOffline,
           Date().timeIntervalSince1970 - Double(finished) < Self.sweepReceiptSeconds {
            return .finished(status)
        }
        return nil
    }

    /// 「自动匹配完了」那句在进度卡上留几秒。
    private static let sweepReceiptSeconds: Double = 8

    var body: some View {
        GeometryReader { geometry in
            let shownSidebarWidth = CGFloat(LyricsManagerSidebarWidth.shown(
                stored: sidebarWidth, windowWidth: Double(geometry.size.width), inset: Double(Self.panelInset)))
            Group {
                HStack(spacing: 0) {
                    sidebar
                        .frame(width: shownSidebarWidth)
                        .padding(.leading, Self.panelInset)
                        .padding(.vertical, Self.panelInset)
                        .overlay(alignment: .trailing) {
                            LyricsManagerSidebarHandle(
                                onDrag: { dx in
                                    if sidebarDragStart == nil { sidebarDragStart = Double(shownSidebarWidth) }
                                    guard let start = sidebarDragStart else { return }
                                    sidebarWidth = LyricsManagerSidebarWidth.clamped(start + Double(dx))
                                },
                                onDragEnd: {
                                    sidebarDragStart = nil
                                    persistSidebarWidth()
                                },
                                onDoubleClick: {
                                    sidebarWidth = LyricsManagerSidebarWidth.standard
                                    persistSidebarWidth()
                                })
                            .offset(x: 6)
                        }
                    detailColumn
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                // 窗口开着期间换歌就跟着重新定位——不然停留在"开窗那一刻播的那首",见
                // LyricsManagerNowPlayingObserver 类头注。首次挂载时 trackSignature 已经是
                // 当前播放那首(CombineLatest3 订阅即发一次),不会跟 pendingAutoFocus 那次
                // 开窗定位重复触发;这里只在**后续**换歌时才会再跑一次。
                .onChange(of: nowPlaying.trackSignature) { _, _ in
                    // 必须先刷占位行再定位——focusCurrentlyPlaying 里"占位行也能被定位到"
                    // 那道判断读的是 placeholderSummary,换歌那一刻它还是上一首的,先刷新
                    // 才能让新歌(如果也在搜索中)被正确定位到。
                    refreshPlaceholder()
                    let previous = nowPlayingKey
                    refreshNowPlayingKey()
                    // 选中的正是上一首正在放的歌(或什么都没选)才跟着换,点了别的歌就不动;列表不滚动(见 11 章决策 64)。
                    // 正在改歌词或多选了一批时也不动:选中整个换成新歌,编辑缓冲随之重载,敲的内容没有任何提示就没了。
                    // 解析决策面板开着时也不动:它读的是选中那首(见 11 章决策 86)。同曲条目面板和
                    // 别的确认框同理:面板读的是选中那首,开着时换掉,内容当场变成另一首,「统一用这一份」会作用到新歌上。
                    // 「搜索歌词…」窗口是独立的一扇、自己记着为哪首开的,不在这里拦。
                    let followsPlayback = selectedKeys.isEmpty || previous.map { selectedKeys == [$0] } == true
                    guard followsPlayback, !isEditorDirty, editMode == .preview, !showDecisionSheet,
                          !showSongVersions, !windowFrame.hasAttachedSheet else { return }
                    focusCurrentlyPlaying(scroll: false)
                }
                // 窗口开着期间引擎一直在写缓存:占位行等它写完才能「顶替」成真实条目,补空扫描每条
                // 搜完都会改文件,平时也会给已有的歌补译文、加新歌。换歌 / reload 都不会在这些时刻自动
                // 发生,得有个人主动再问一次磁盘。占位行在等、或扫描刚补出一首 / 一轮开始或结束时每拍都问,
                // 其余时候放慢到 LyricsManagerRefresh.idleInterval 一次;reload(onlyIfChanged: true) 在文件没变时
                // 只是一次 stat。窗口关掉这个 .task 自动取消,不会有常驻计时器漏在后台;窗口看不见
                // (windowSurface)时整个停掉,重新看得见时从头来一遍(先按指纹读一次,再接着轮询)。
                .task(id: windowSurface.isVisible) {
                    guard windowSurface.isVisible else { return }
                    let revealStart = CFAbsoluteTimeGetCurrent()
                    // 两份状态文件先读,再重读缓存:后读的话扫描明明在跑,进度卡头几秒是空着的。状态文件一律在后台读
                    // (`readWithFullScan`),主线程上不 stat(14 章决策 194)。
                    let first = await LyricsFillSweep.readWithFullScan()
                    guard !Task.isCancelled else { return }
                    fillSweepStatus = first.fill
                    fullScanState = first.full
                    await store.reload(onlyIfChanged: true)
                    refreshPlaceholder()
                    await LyricsManagerBaseline.logReveal(since: revealStart)
                    while !Task.isCancelled {
                        // 扫描跑着时 2 秒一次(进度文件每条都推进,进度卡要跟着动),刚点了自动匹配、
                        // 等引擎接手那几秒 1 秒一次,没在跑就 5 秒。
                        let interval: Double = fillSweepPending ? 1 : (fillSweepStatus?.running == true ? 2 : 5)
                        try? await Task.sleep(for: .seconds(interval))
                        guard !Task.isCancelled else { continue }
                        // 进度文件按 mtime 读(LyricsFillSweep.current 内部缓存),Equatable
                        // 没变就不赋值——不制造无意义的重渲染。
                        let files = await LyricsFillSweep.readWithFullScan()
                        guard !Task.isCancelled else { continue }
                        let previous = fillSweepStatus
                        let sweep = files.fill
                        if sweep != fillSweepStatus { fillSweepStatus = sweep }
                        if files.full != fullScanState { fullScanState = files.full }
                        if fillSweepPending && !LyricsFillSweep.isPending(status: sweep) { fillSweepPending = false }
                        // 扫描期间缓存文件每搜完一首都会变,可列表上看得见的东西只在补出一首、一轮开始或结束
                        // 时才变(LyricsFillSweep.changesVisibleRows);每条都整份重读一次要一两秒 CPU。
                        let busy = placeholderSummary != nil
                            || LyricsFillSweep.changesVisibleRows(previous: previous, current: sweep)
                        guard LyricsManagerRefresh.shouldPoll(busy: busy,
                                                              sinceLastIdle: Date().timeIntervalSince(lastIdleRefresh))
                        else { continue }
                        if !busy { lastIdleRefresh = Date() }
                        await store.reload(onlyIfChanged: true)
                        refreshPlaceholder()
                    }
                }
            }
            .releasedWhenWindowClosed(closedContent)
        }
        // 标题栏透明、内容铺到顶(场景挂 .windowStyle(.hiddenTitleBar)),红绿灯落在侧栏左上角。
        .ignoresSafeArea()
        .background(Color(nsColor: .textBackgroundColor))
        .frame(minWidth: Self.minimumWindowSize.width, idealWidth: Self.defaultWindowSize.width,
               minHeight: Self.minimumWindowSize.height, idealHeight: Self.defaultWindowSize.height)
        // 窗口标题跟着界面语言走:App.swift 里 Window 的标题只在构造场景时求值一次,body 随 languageSettings 重算时这里
        // 每次重新应用(同欢迎页)。标题栏藏着,标题出现在 Dock 右键的窗口列表、调度中心和辅助功能里。
        .navigationTitle(L10n.t("歌词管理"))
        // 撑高标题栏(有工具栏时 52pt),红绿灯落在离左上角约 19pt 处、正好在侧栏圆角里。见 EmptyUnifiedToolbar。
        .background(EmptyUnifiedToolbar())
        // 零尺寸探针拿真实 NSWindow 交给 windowFrame——只借视图树把 NSView 挂进窗口,不参与布局。
        .background(LyricsManagerWindowCapture(controller: windowFrame, surface: windowSurface).frame(width: 0, height: 0))
        // 窗口看不看得见往下传(`previewHostVisible`,同「搜索歌词…」窗口)。这里的预览没有对照栏,当前句由播放侧推过来、
        // 不走表,这个值只进 `debug/state` 的 `hostVisible`;按自己时间轴走表、看不见时停表的是搜索窗口里的候选预览。
        .environment(\.previewHostVisible, windowSurface.isVisible)
        .onReceive(NotificationCenter.default.publisher(for: DebugDeepLinks.managerVisibilityNotification)) {
            windowSurface.debugOverride = ($0.object as? NSNumber)?.boolValue
        }
        .background(shortcutButtons)
        // 刻意挂在最外层 —— 跟侧栏上的「清空全部缓存」、List 上的「删除」、详情那一栏的放弃修改
        // 分处不同层级。同一条修饰符链上叠多个呈现修饰符历史上有
        // 互相顶掉的问题(见那两处各自的注释),分层挂就不用去论证"这个版本会不会冲突"。
        .confirmationDialog(
            L10n.t("确定要清空全部歌词时间轴校准吗？"),
            isPresented: $showClearOffsetsConfirm,
            titleVisibility: .visible
        ) {
            Button(L10n.t("清空全部时间轴校准"), role: .destructive) {
                LyricsOffsetStore.shared.clearAllTrackOffsets()
                PlaybackCoordinator.shared.refreshLyricsOffsetForCurrentTrack()
                // 详情页输入框也归零,不然还显示旧值,这时回车会把刚清掉的值写回去;借用来源一起清。
                showStoredOffset(0)
                offsetBorrowedFrom = nil
            }
            Button(L10n.t("取消"), role: .cancel) {}
        } message: {
            Text(String(format: L10n.plural("将清除 %d 首歌曲的手动时间轴校准，此操作无法撤销。歌词内容和设置中的「时间轴偏移」不受影响。清除后，这些歌曲将恢复自动更新歌词源", count: offsets.trackOffsetCount), offsets.trackOffsetCount))
        }
        // 侧栏「⋯」菜单里的「重新匹配整个歌词库」。文案、待扫首数与预计时长跟设置页那一行共用同一份
        // (LyricsLibraryStatsPanel 的几个静态函数),两个入口说的数不能分叉。
        .confirmationDialog(
            L10n.t("重新匹配整个歌词库？"),
            isPresented: $confirmFullScan,
            titleVisibility: .visible
        ) {
            Button(L10n.t("开始扫描")) {
                if LyricsFillSweep.requestFullScan() { fillSweepPending = true; fillSweepPendingIsFull = true }
            }
            Button(L10n.t("取消"), role: .cancel) {}
        } message: {
            // message 闭包不管确认框弹没弹,每次 body 求值都会执行;按开关门住,不弹时一次都不算。
            if confirmFullScan { Text(fullScanConfirmMessage) }
        }
        // 电台校准的清空确认。同样单独挂一层,理由见上面那条。
        .confirmationDialog(
            L10n.t("确定要清空全部电台校准吗？"),
            isPresented: $showClearRadioOffsetsConfirm,
            titleVisibility: .visible
        ) {
            Button(L10n.t("清空全部电台校准"), role: .destructive) {
                LyricsOffsetStore.shared.clearAllRadioOffsets()
                PlaybackCoordinator.shared.refreshLyricsOffsetForCurrentTrack()
            }
            Button(L10n.t("取消"), role: .cancel) {}
        } message: {
            Text(String(format: L10n.plural("将清除 %d 首歌曲的电台时间轴校准，此操作无法撤销。这些校准仅在播放电台时生效，清除后不影响正常播放时的歌词", count: offsets.radioOffsetCount), offsets.radioOffsetCount))
        }
        // 恢复确认。跟上面两个确认弹窗一样各挂各的层级,不叠在同一条修饰符链上。
        .confirmationDialog(
            L10n.t("确定要从此备份恢复歌词库吗？"),
            isPresented: $showRestoreSnapshotConfirm,
            titleVisibility: .visible
        ) {
            // key 用「从备份恢复」而不是复用已有的「恢复」—— 那条的英文是 "Reset"
            // (「恢复默认」语境),这里是 restore,复用直接翻错。
            Button(L10n.t("从备份恢复")) {
                guard let snapshot = pendingRestoreSnapshot else { return }
                Task {
                    restoreSnapshotResult = await store.restoreFromAutoSnapshot(snapshot)
                        ?? L10n.t("无法读取这份备份")
                    pendingRestoreSnapshot = nil
                }
            }
            Button(L10n.t("取消"), role: .cancel) { pendingRestoreSnapshot = nil }
        } message: {
            // 说清楚它**不是**"回到那一刻的状态":铺文件是覆盖+新增,不删除备份里没有的
            // 条目(restore 走的是 LyricsBackupArchive.plan,只有 added/overwritten 两类)。
            // 用户以为是整体回滚、结果发现之后新解析的歌还在,那是另一种惊吓。
            Text(L10n.t("备份中的歌词文件将写回歌词文件夹：同名文件会被覆盖，缺少的文件会补齐；备份之后新增的歌曲不受影响。恢复后立即生效，无需重启"))
        }
        .alert(L10n.t("恢复歌词库"), isPresented: Binding(
            get: { restoreSnapshotResult != nil },
            set: { if !$0 { restoreSnapshotResult = nil } }
        )) {
            Button(L10n.t("好"), role: .cancel) { restoreSnapshotResult = nil }
        } message: {
            Text(restoreSnapshotResult ?? "")
        }
        // 见 AuxiliaryWindowActivation 注释——只记账,不碰 Dock 图标。
        .onAppear {
            guard closedContent.windowAppeared() else { return }
            AuxiliaryWindowActivation.windowDidAppear("lyrics-manager")
            store.holdSnapshot("lyrics-manager")
            store.refreshTrashVolume()
        }
        // 窗口开着时在设置里换了歌词文件夹。这里收到时属性还没换上,下一轮主线程再查。
        .onReceive(FeatureSettingsStore.shared.$lyricsDir.dropFirst().removeDuplicates().receive(on: DispatchQueue.main)) { _ in
            store.refreshTrashVolume()
        }
        // 切回 App 时重新读一次盘。
        //
        // 列表是**开窗那一刻的快照**,而引擎在窗口开着期间会持续往同一个文件写:新歌
        // 是新增条目,给已有歌补机翻译文/逐字时间轴则是原地更新。不刷新的话,一首刚补上译文
        // 的歌在列表里始终不亮绿色的译文标记,而歌词本身在悬浮窗里是正常显示的
        // (那条路径读的是实时数据)。
        //
        // 挑"App 重新激活"当触发点,而不是上文件监听:典型用法就是切出去听歌、过一阵切回来,
        // 这个时机覆盖得住,而且 reload() 会把读盘+解析(缓存大了要 30ms 以上)放后台线程,
        // 不像 FSEvent 那样需要自己做防抖。窗口一直摆在副屏、人从不切走的情况由列表那条轮询的
        // 闲时档兜住(见 LyricsManagerRefresh)。
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // onlyIfChanged:绝大多数激活时缓存文件根本没变,mtime 指纹相同就整条链
            // (读盘/解析/重建/summaries 重发布 → List 全量 diff)都不跑。
            Task {
                await store.reload(onlyIfChanged: true)
                refreshPlaceholder()
            }
        }
        // 重读之后选着的歌手 / 专辑可能已经不在了(那几首被删了、改了标签):下拉会指着一个不存在的项,
        // 列表空着也看不出为什么。回到「全部」。
        // 关窗后快照清掉时列表也换成空的,那不算「不在了」,筛选留着等下次开窗。
        .onChange(of: store.summariesGeneration) { _, _ in
            guard !store.summaries.isEmpty else { return }
            if let a = artistFilter, !store.distinctArtists.contains(where: { $0.title == a }) { artistFilter = nil }
            if let b = albumFilter, !store.distinctAlbums.contains(where: { $0.title == b }) { albumFilter = nil }
            dropAlbumOfOtherArtist()
        }
        .onDisappear {
            guard closedContent.windowDisappeared() else { return }
            AuxiliaryWindowActivation.windowDidDisappear("lyrics-manager")
            // 关窗后快照(连同列表约 300 MB)由 store 延时清掉,下次开窗重新读盘(约 0.7 秒)。
            store.releaseSnapshot("lyrics-manager")
            // 见 pendingAutoFocus 的注释:@State 会跨关窗存活,得自己把这个闸复位,
            // 下次开窗才会重新定位一次。
            pendingAutoFocus = true
            // 关窗之后不能再撤。
            dropDetailEcho()
            dropBatchEcho()
            dismissWindowPresentations()
            let cache = filteredCache
            closedContent.releaseLater(windowSurface.window) { cache.clear() }
        }
        .onChange(of: store.summariesGeneration) { _, _ in refreshNowPlayingKey() }
        .onChange(of: placeholderSummary?.key) { _, _ in refreshNowPlayingKey() }
        // 「自动匹配完了」那句在进度卡上留一会儿就收起。
        .task(id: fillSweepStatus?.finishedAt) {
            guard let finished = fillSweepStatus?.finishedAt else { return }
            let age = Date().timeIntervalSince1970 - Double(finished)
            if age < Self.sweepReceiptSeconds {
                try? await Task.sleep(for: .seconds(Self.sweepReceiptSeconds - age))
                guard !Task.isCancelled else { return }
            }
            dismissedSweepReceipt = finished
        }
    }

    /// 窗口最小尺寸:侧栏最窄 440、右边至少 480,加上侧栏外边距。
    private static let minimumWindowSize = CGSize(width: 940, height: 620)
    /// 没存过位置时开出来的尺寸。场景上的 `.defaultSize` 和根视图的 idealWidth / idealHeight 都用它:
    /// 只写 ideal 的话窗口按最小尺寸开出来(见 11 章决策 129)。
    static let defaultWindowSize = CGSize(width: 1360, height: 820)

    /// 不画出来的几颗按钮,只为接窗口级快捷键:⌘F 聚焦搜索、⌘⌫ 删除选中、⌘E 编辑歌词。
    private var shortcutButtons: some View {
        ZStack {
            Button("") { searchFieldFocused = true }
                .keyboardShortcut("f", modifiers: .command)
            // 快捷键取 ⌘⌫ 而不是裸 ⌫:.keyboardShortcut 是**窗口级**快捷键,跟焦点在哪无关,绑裸 ⌫ 会把搜索框和
            // 歌词编辑格子的退格键全抢掉。空选时禁用,按了毫无反应。
            Button("") { deleteSelectionShortcut() }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(selectedVisibleCount == 0)
            Button("") { beginLineEditing() }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(!canEditLyrics)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func deleteSelectionShortcut() {
        // 窗口级快捷键会先于文本框拿到 ⌘⌫:焦点在搜索框或歌词编辑框里时,这一下是「删到行首」,
        // 替文本框做完就返回,别弹删除确认。
        if let text = NSApp.keyWindow?.firstResponder as? NSTextView,
           NSApp.currentEvent?.type == .keyDown {
            text.deleteToBeginningOfLine(nil)
            return
        }
        requestDelete(selectedKeys)
    }

    private func refreshWithFeedback() {
        Task {
            await store.reload()
            // 占位行跟着磁盘核对一次:引擎刚写完那首的话,不刷新会跟真实行在列表里各占一行。
            refreshPlaceholder()
            // 重新读盘之后缓存内容可能已经变了(引擎自己写过、或别处删过),选中集合里
            // 可能残留已经不存在的 key——跟筛选变化那条 onChange 同一个道理,收敛一次。占位行不在 summaries 里,
            // 还在的话别把它的选中收掉。
            var valid = Set(store.summaries.map(\.key))
            if let placeholder = placeholderSummary { valid.insert(placeholder.key) }
            selectedKeys.formIntersection(valid)
            // 还是读不出来就不打勾:列表中间照旧写着读不出来。
            guard store.unreadable == nil else { return }
            withAnimation { showRefreshedFeedback = true }
            try? await Task.sleep(for: .seconds(1))
            withAnimation { showRefreshedFeedback = false }
        }
    }

    // N == 1 时沿用原来那条带歌名的单曲文案(既有词条,不新造);N ≥ 2 只给数量,不列歌名——
    // confirmationDialog 的 message 是不可滚动的小字,列十几首要么撑爆要么截断,而左侧列表里
    // 那些行本来就正高亮着,弹窗再列一遍是重复且更难读(Finder/照片/邮件都是只给数量)。
    private var batchDeleteTitle: String {
        if pendingDeleteKeys.count == 1,
           let summary = store.summary(forKey: pendingDeleteKeys[0]) {
            return String(format: L10n.t("确定要删除「%@ - %@」的本地记录吗？"),
                          summary.shownArtist.isEmpty ? L10n.t("未知歌手") : summary.shownArtist, summary.shownTitle)
        }
        return String(format: L10n.plural("确定要删除选中的 %@ 条本地记录吗？", count: pendingDeleteKeys.count), "\(pendingDeleteKeys.count)")
    }

    // 三条完整独立的句子,不在运行时拼接——拼出来的句子英文侧语序没法翻。
    // "其中 N 条是人工修正过的" 单独成一条:那是这批里唯一删了真找不回来的东西(其余条目
    // 下次播放会重新解析),属于决策信息,值得在确认这一刻单独点出来。
    private var batchDeleteMessage: String {
        let notice = deletionNotice
        let manual: Int
        switch notice.manual {
        case _ where pendingDeleteKeys.count == 1:
            var lines = [L10n.t("已导出的歌词文件将一并删除。再次播放这首歌曲时会重新匹配，结果可能不同")]
            if case .thisOne(let recoverable) = notice.manual {
                lines.append(recoverable ? L10n.t("此歌词经过人工修正，删除前会自动备份，可在「⋯」菜单中恢复")
                                         : L10n.t("此歌词经过人工修正，删除后无法恢复"))
            }
            return lines.joined(separator: "\n")
        case .some(let n): manual = n
        case .none, .thisOne: manual = 0
        }
        if notice.promisesBackup {
            guard manual > 0 else {
                return L10n.t("已导出的歌词文件将一并删除。删除前会自动备份，可在「⋯」菜单中恢复。再次播放这些歌曲时会重新匹配，结果可能不同")
            }
            return String(format: L10n.t("已导出的歌词文件将一并删除，其中 %@ 条经过人工修正。删除前会自动备份，可在「⋯」菜单中恢复。再次播放这些歌曲时会重新匹配，结果可能不同"), "\(manual)")
        }
        if manual > 0 {
            return String(format: L10n.t("已导出的歌词文件将一并删除，此操作无法撤销；其中 %@ 条经过人工修正。再次播放这些歌曲时会重新匹配，结果可能不同"), "\(manual)")
        }
        return L10n.t("已导出的歌词文件将一并删除，此操作无法撤销。再次播放这些歌曲时会重新匹配，结果可能不同")
    }

    /// 确认框该说哪几件事,删的时候也按它答应过的来。
    private var deletionNotice: LyricsDeletionNotice {
        let pending = Set(pendingDeleteKeys)
        return .resolve(count: pendingDeleteKeys.count,
                        manual: store.summaries.filter { pending.contains($0.key) && $0.isManualOriginal }.count,
                        backup: store.deletionTakesSnapshot(count: pendingDeleteKeys.count))
    }

    private func performPendingDelete() {
        let victims = Set(pendingDeleteKeys)
        guard !victims.isEmpty else { return }
        let promised = deletionNotice.promisesBackup
        Task {
            await store.delete(keys: victims, snapshot: promised)
            // 已删的 key 必须自己从选中集合里拿掉,别指望 SwiftUI 替你收拾。
            selectedKeys.subtract(victims)
            dropEditorIfEntryGone()
            // 故意不清空 pendingDeleteKeys:弹窗的标题/按钮文案都读它的 count,在关闭动画
            // 还没走完时清掉会让按钮文字闪一下"删除 0 条"。它每次 requestDelete 都会被整体
            // 覆盖,留着上一批的内容不会被误用。
            // 失败时不叠加"已删除"反馈——列表下面那条红色 lastError 横幅已经在说了,
            // 两套反馈同时出现互相矛盾(跟采纳联网候选那里的处理一致)。
            guard store.lastError == nil else { return }
            withAnimation { showDeletedFeedback = true }
            try? await Task.sleep(for: .seconds(1))
            withAnimation { showDeletedFeedback = false }
        }
    }

    // 多选时右侧:先确认「选中的就是我以为的那批」(叠起来的封面、首数、各档数量、清单),再给批量能做的那几样。
    // 不放编辑器、不放占用空间——算这批的真实体积要对 lyrics/ 目录做 4N 次 stat,而"删歌词"本来也不是为了腾空间。
    private var batchSelectionPanel: some View {
        let ordered = selectedVisibleKeys
        // 按 key 走索引取,不对全库过滤:选中几首就查几次。
        let pickedInOrder = ordered.compactMap { store.summary(forKey: $0) }
        let picked = pickedInOrder
        let manual = picked.filter(\.isManualOriginal).count
        let wordTiming = picked.filter(\.hasWordTiming).count
        // 「无歌词」这颗只数**真的缺**的:确证过的纯音乐、有纯文本兜底的都不该算进去,
        // 否则数字跟行上的徽章互相矛盾(行显示「纯音乐」/「仅纯文本」、上面却说它是无歌词)。
        // 「源里有歌、无词」同理单独一颗,跟行上的徽章一一对应。
        let noLyrics = picked.filter { !$0.hasLyrics && !$0.isInstrumental && !$0.hasPlainTextFallback }
        // 「最近一轮零应答」再切一档,顺序必须跟行徽章的判定链一致
        // (零应答 → 源里有歌无词 → 真的没有),否则面板上的数字跟行上的徽章又会互相矛盾。
        let noResponder = noLyrics.filter { $0.missReason == .noReply }.count
        let indexed = noLyrics.filter { $0.missReason == .listed }.count
        let missing = noLyrics.count - indexed - noResponder
        // 「重新自动匹配选中的…」喂给引擎的 key,口径见 EnrichCacheStore.isFillSweepRetryable。
        let retryable = picked.filter(EnrichCacheStore.isFillSweepRetryable).map(\.key)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer()
                Button {
                    selectedKeys.removeAll()
                } label: {
                    Label(L10n.t("取消选择"), systemImage: "xmark")
                }
                .keyboardShortcut(.cancelAction)
                .settingsGlassButtons()
            }
            .frame(height: 52)
            .background(WindowDragHandle())
            HStack(alignment: .center, spacing: 22) {
                LyricsManagerStackedCovers(urls: pickedInOrder.prefix(4).map(\.coverURL))
                VStack(alignment: .leading, spacing: 8) {
                    Text(String(format: L10n.plural("已选择 %@ 首", count: picked.count), "\(picked.count)"))
                        .font(.system(size: 28, weight: .bold))
                    // 几个统计各自独立成词条,不在运行时拼成一句长句;为 0 的那项整个不显示。
                    SettingsFlowRow(spacing: 6) {
                        if manual > 0 {
                            InfoChip(icon: "pencil.circle.fill", text: String(format: L10n.t("人工修正 %@ 首"), "\(manual)"), tint: .secondary)
                        }
                        if wordTiming > 0 {
                            InfoChip(icon: "text.word.spacing", text: String(format: L10n.t("逐字时间轴 %@ 首"), "\(wordTiming)"), tint: .secondary)
                        }
                        if missing > 0 {
                            InfoChip(icon: "text.badge.xmark", text: String(format: L10n.t("无歌词 %@ 首"), "\(missing)"), tint: .secondary)
                        }
                        if noResponder > 0 {
                            InfoChip(icon: "antenna.radiowaves.left.and.right.slash",
                                     text: String(format: L10n.t("无源应答 %@ 首"), "\(noResponder)"), tint: .secondary)
                        }
                        if indexed > 0 {
                            InfoChip(icon: "music.note", text: String(format: L10n.t("已收录、无歌词 %@ 首"), "\(indexed)"), tint: .secondary)
                        }
                    }
                    if manual > 0 {
                        Text(store.deletionTakesSnapshot(count: picked.count)
                             ? L10n.t("删除前会自动备份，可在「⋯」菜单中恢复") : L10n.t("人工修正过的歌词删除后无法恢复"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 8)
            SettingsFlowRow(spacing: 10) {
                // 让引擎现在就把这批里没词的重新匹配一遍,不用等每首歌各自再被播到。走 LyricsFillSweep 请求文件,
                // 进度在侧栏底部那张卡上。一次只允许一轮在跑,跑着的时候置灰。
                if !retryable.isEmpty {
                    Button {
                        requestFillSweep(retryable)
                    } label: {
                        Label(String(format: L10n.t("重新自动匹配选中的 %@ 首"), "\(retryable.count)"),
                              systemImage: "wand.and.stars")
                    }
                    .settingsProminentGlassButton(tint: .accentColor)
                    .disabled(fillSweepStatus?.running == true || fillSweepPending)
                }
                Group {
                    Button {
                        markInstrumental(ordered)
                    } label: {
                        Label(L10n.t("全部标为纯音乐"), systemImage: "pianokeys")
                    }
                    .disabled(markingInstrumental || editingAny(ordered))
                    Button(role: .destructive) {
                        requestDelete(selectedKeys)
                    } label: {
                        Label(String(format: L10n.plural("删除选中的 %@ 条", count: picked.count), "\(picked.count)"), systemImage: "trash")
                            .foregroundStyle(.red)
                    }
                }
                .settingsGlassButtons()
                .buttonBorderShape(.capsule)
            }
            .controlSize(.large)
            .padding(.top, 22)
            batchEchoRow
            Divider().padding(.top, 22)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(pickedInOrder) { summary in
                        batchRow(summary)
                    }
                }
                .padding(.top, 10)
                .padding(.bottom, 30)
            }
        }
        .padding(.leading, 30)
        .padding(.trailing, 22)
    }

    private func batchRow(_ summary: EnrichCacheStore.Summary) -> some View {
        HStack(spacing: 11) {
            LyricsManagerCover(url: summary.coverURL, image: summary.key == nowPlayingKey ? nowPlaying.artwork : nil,
                               size: 32, radius: 6)
            VStack(alignment: .leading, spacing: 1) {
                Text(summary.shownTitle)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(LyricsManagerSongRow.artistAndAlbum(summary, album: summary.isListedMV ? L10n.t("MV") : albumDisplay(summary.displayAlbum)))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if summary.isManualOriginal {
                Image(systemName: "pencil.circle.fill")
                    .foregroundStyle(.orange)
                    .help(L10n.t("已人工修正"))
                    .accessibilityLabel(L10n.t("已人工修正"))
            } else if summary.isManual {
                Image(systemName: "pencil.circle")
                    .foregroundStyle(.orange)
                    .help(L10n.t("沿用同曲条目的人工修正"))
                    .accessibilityLabel(L10n.t("沿用同曲条目的人工修正"))
            }
            VStack(alignment: .trailing, spacing: 1) {
                LyricsManagerSongStatus(summary: summary)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                if summary.durationSecs > 0 {
                    Text(Self.durationText(summary.durationSecs))
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    /// 侧栏「⋯」菜单里的东西:自动匹配缺失的歌词,占用与清理,从自动备份恢复。
    @ViewBuilder
    private var libraryMenu: some View {
        autoMatchMenuSections
        Section {
            Button {
                chooseBatchImportFolder()
            } label: {
                Label(L10n.t("导入歌词文件夹…"), systemImage: "square.and.arrow.down.on.square")
            }
            .help(L10n.t("将文件夹中的歌词文件对应到歌词库中的歌曲，导入前可预览"))
            Button {
                showImportLibrary = true
            } label: {
                Label(L10n.t("导入库…"), systemImage: "tray.full")
            }
            .help(L10n.t("查看和删除导入的歌词，设置监视文件夹"))
        }
        storageMenuSections
    }

    /// 「导入歌词文件夹…」:选一个文件夹(含子文件夹),弹预览面板。
    private func chooseBatchImportFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.t("导入")
        panel.message = L10n.t("选择存放歌词文件的文件夹")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        batchImportRequest = LyricsBatchImportRequest(folder: url)
    }

    /// 「自动匹配缺失歌词」:让引擎现在就把没歌词的存量条目重新匹配一遍,不用等每首歌各自再被播到(补空路径设计上
    /// 只在重播时触发,见 lyrimuse-engine/lyricsfillsweep.go 头注)。两个入口:全库、或当前筛选出来的那批(只在筛选
    /// 真的缩小了范围时才出现,免得两个数字一样的项并排);另一节是「重新匹配整个歌词库…」。跑着的时候这里是这一轮的详情和
    /// 「停止」——一次只允许一轮;侧栏底部那张进度卡说的是同一轮。
    /// 上一轮的结果留在菜单里当收据:搜了几首、找到几首,不然点完只看到列表里几行悄悄变了。
    @ViewBuilder
    private var autoMatchMenuSections: some View {
        let status = fillSweepStatus
        let running = status?.running == true
        let retryableAll = retryableAllKeys
        let retryableVisible = retryableVisibleKeys
        // 菜单照 macOS 菜单的写法:菜单项是动作(动词开头,弹确认框的带「…」),状态是菜单顶上 / 底下
        // 各一两行灰字(Time Machine 那种「最近备份：…」),规则说明放进悬停提示和确认框,不占菜单行。
        if let status, running {
            // 这一轮**不一定**是自动匹配:「重新匹配整个歌词库」复用同一条通道(状态文件、
            // 单轮互斥、取消都共用,见 lyrimuse-engine/lyricsfullscan.go 头注),所以文案都得
            // 按 isFullScan 分流。
            let isFull = status.isFullScan
            // 顶上是此刻在做什么(标题)+ 进度与结果分布 + 大约还要多久;文字跟设置页那两行的进度详情共用
            // (FillSweepProgressText)。
            Section {
                ForEach(FillSweepProgressText.lines(status, fallbackSecondsPerTrack: isFull
                        ? fullScanFallbackSecondsPerTrack
                        : FillSweepProgressText.fillSecondsPerTrack(gapSecs: FeatureSettingsStore.shared.lyricsSweepGapSecs)),
                        id: \.self) { MenuBlankIconLabel(title: $0) }
            } header: {
                Text(FillSweepProgressText.title(status))
            }
            // 最近几首:结果只用图标说,行里只放「歌名 — 歌手」。
            if let recent = status.recent, !recent.isEmpty {
                Section {
                    ForEach(Array(recent.enumerated()), id: \.offset) { _, item in
                        Label(LyricsFillSweep.displayName(key: item.key),
                              systemImage: FillSweepProgressText.recentSymbol(item, isFullScan: isFull))
                    }
                } header: {
                    Text(L10n.t("最近完成"))
                }
            }
            Section {
                Button(role: .destructive) {
                    LyricsFillSweep.requestCancel()
                } label: {
                    Label(isFull ? L10n.t("停止重新匹配") : L10n.t("停止自动匹配"),
                          systemImage: "stop.circle")
                }
            }
        } else {
            // 窄档:只搜没词的。数量写进动作里(「自动匹配 165 首缺失的歌词」)。规则(逐首、间隔、跳过哪些)放悬停提示;
            // 这里点出来的是手动那一轮,间隔是引擎的 lyricsManualSweepGap,改那边记得改提示。
            Section {
                Button {
                    if LyricsFillSweep.request(keys: []) { fillSweepPending = true; fillSweepPendingIsFull = false }
                } label: {
                    Label(String(format: L10n.plural("自动匹配 %@ 首缺失的歌词", count: retryableAll.count), "\(retryableAll.count)"),
                          systemImage: "wand.and.stars")
                }
                .disabled(retryableAll.isEmpty || fillSweepPending)
                .help(L10n.t("逐首联网搜索，每首间隔约 5 秒；跳过纯音乐和人工修正过的歌曲"))
                // 只靠搜索框缩小范围也算(hasActiveFilters 不含关键词)。
                if (hasActiveFilters || !committedSearchText.isEmpty) && retryableVisible.count != retryableAll.count {
                    Button {
                        if LyricsFillSweep.request(keys: retryableVisible) { fillSweepPending = true; fillSweepPendingIsFull = false }
                    } label: {
                        Label(String(format: L10n.plural("仅自动匹配筛选出的 %@ 首", count: retryableVisible.count), "\(retryableVisible.count)"),
                              systemImage: "line.3.horizontal.decrease.circle")
                    }
                    .disabled(retryableVisible.isEmpty || fillSweepPending)
                    .help(L10n.t("逐首联网搜索，每首间隔约 5 秒；跳过纯音乐和人工修正过的歌曲"))
                }
            }
            // 宽档:连已有歌词的也重新选一遍(设置页「歌词库」那一行的同一个入口)。弹确认框,所以带「…」;
            // 范围说明、待扫首数和预计时长都在确认框里。引擎还没数过待扫首数时不给这个入口(同设置页那一行)。
            if fullScanState?.pending != nil {
                Section {
                    Button {
                        confirmFullScan = true
                    } label: {
                        Label(L10n.t("重新匹配整个歌词库…"), systemImage: "arrow.clockwise")
                    }
                    .disabled(fillSweepPending)
                    .help(L10n.t("已有歌词的歌曲也会重新匹配；人工修正、已校准时间轴和纯音乐的歌曲除外"))
                }
            }
            // 上一轮自动匹配的收据,一行灰字。全量扫库那一轮的收据不在这里给:两轮共用同一份状态文件,而全量的
            // done/filled 是整场累计的几千首,放在这里会被读成自动匹配搜了几千首(设置页那一行同一道判断)。
            // 一首都没搜的那一轮也不给,除非是断网停下的 —— 那时要说清楚为什么停。
            // 自动那一轮因为低电量模式停着时另起一行说。
            if status?.isPausedLowPower == true {
                Section { MenuBlankIconLabel(title: FillSweepProgressText.pausedLowPower) }
            }
            if let status, status.finishedAt != nil, !status.isFullScan,
               status.done > 0 || status.isOffline {
                Section {
                    MenuBlankIconLabel(title: String(format: L10n.t("上次自动匹配 %1$@ 首，找到 %2$@ 首"), "\(status.done)", "\(status.filled)"))
                    // 停下的两种情形另说一句,免得"搜了 12 首"被当成全部。
                    if status.isOffline {
                        MenuBlankIconLabel(title: L10n.t("因网络不可用已停止"))
                    } else if status.cancelled == true {
                        MenuBlankIconLabel(title: L10n.t("已手动停止"))
                    }
                }
            }
        }
    }

    /// 占用与清理:清空全部缓存、清空时间轴校正(单曲 / 电台两层),以及清空或批量删除之前自动打的快照。
    @ViewBuilder
    private var storageMenuSections: some View {
        // 「共 N 条，占用 X」紧贴着「清空全部缓存」这个不可撤销的操作,让人在点下去之前先看清自己要删掉多少东西。
        Section {
            // 读不出来时不知道有没有无效记录,这一项不摆。
            if store.unreadable == nil {
                let cleanup = cleanupKeys
                Button {
                    pendingCleanupKeys = cleanup
                    showCleanupConfirm = true
                } label: {
                    Label(cleanup.isEmpty ? L10n.t("未发现无效记录")
                                          : String(format: L10n.plural("清理 %@ 条无效记录…", count: cleanup.count), cleanup.count.formatted()),
                          systemImage: "sparkles")
                }
                .disabled(cleanup.isEmpty)
            }
            Button(role: .destructive) {
                showClearAllConfirm = true
            } label: {
                Label(L10n.t("清空全部缓存…"), systemImage: "trash")
            }
            // 读不出来时不知道有多少条,也备份不了里面的内容。
            .disabled(store.unreadable != nil)
        } header: {
            Text(store.unreadable != nil ? L10n.t("无法读取歌词记录")
                                         : String(format: L10n.t("共 %d 条，占用 %@"), store.summaries.count, cacheSizeText))
        }
        // 时间轴校正值单独一段、单独一个清空入口:它跟歌词内容存在两个完全不同的地方
        // (UserDefaults vs 缓存 JSON + lyrics/ 文件夹),清哪一个都不该连带另一个。
        Section {
            Button(role: .destructive) {
                showClearOffsetsConfirm = true
            } label: {
                Label(L10n.t("清空全部时间轴校准…"), systemImage: "timer")
            }
            .disabled(offsets.trackOffsetCount == 0)
        } header: {
            Text(String(format: L10n.plural("已校准 %d 首歌的歌词时间轴", count: offsets.trackOffsetCount),
                        offsets.trackOffsetCount))
        }
        // 电台那一层再单独一段:上面修的是"这份歌词自己的时间轴不准",这里修的是"电台的元数据比
        // 声音晚"(见 LyricsOffsetStore.radioOffsets)。整段只在真的调过时才出现。
        if offsets.radioOffsetCount > 0 {
            Section {
                Button(role: .destructive) {
                    showClearRadioOffsetsConfirm = true
                } label: {
                    Label(L10n.t("清空全部电台校准…"), systemImage: "dot.radiowaves.left.and.right")
                }
            } header: {
                Text(String(format: L10n.plural("已校准 %d 首歌在电台上的时间轴", count: offsets.radioOffsetCount),
                            offsets.radioOffsetCount))
            }
        }
        // 清空/批量删除之前自动打的快照,就地给一个恢复入口:必须在**同一个菜单**里,这两个不可撤销的按钮就在
        // 上面两段,手滑之后第一反应是回到刚才点错的地方找后悔药。列表现读、不缓存:刚打的那份必须立刻出现在这里。
        let snapshots = LyricsBackupStore.autoSnapshots()
        if !snapshots.isEmpty, store.allowsRestore {
            Section {
                ForEach(snapshots) { snapshot in
                    Button {
                        requestRestore(snapshot)
                    } label: {
                        Label(Self.snapshotTitle(snapshot), systemImage: "clock.arrow.circlepath")
                    }
                }
            } header: {
                Text(L10n.t("从自动备份恢复"))
            }
        }
    }

    /// 全量扫库还没跑完一首时估剩余时长用的每首秒数(引擎发布的值,没有时是设置页同一个兜底)。
    private var fullScanFallbackSecondsPerTrack: Double {
        LyricsLibraryStatsPanel.fullScanSecondsPerTrack(fullScanState, gapSecs: FeatureSettingsStore.shared.lyricsSweepGapSecs)
    }

    /// 「重新匹配整个歌词库？」确认框正文。首数是引擎数好发布的(`LyricsFullScan.State.pending`)。
    private var fullScanConfirmMessage: String {
        guard let state = fullScanState else { return "" }
        return LyricsLibraryStatsPanel.fullScanConfirmMessage(
            pending: state.pending ?? 0, secondsPerTrack: LyricsLibraryStatsPanel.fullScanSecondsPerTrack(state, gapSecs: FeatureSettingsStore.shared.lyricsSweepGapSecs))
    }

    // 口径本体挪到 EnrichCacheStore.byteText —— 设置页「歌词库」那一行是第三处要显示同一个
    // 字节数的地方,再各自 new 一个 ByteCountFormatter 迟早分叉(见那边的头注)。
    private var cacheSizeText: String {
        EnrichCacheStore.byteText(store.totalSizeBytes)
    }

    /// 一份自动备份在菜单里写的。纯排版,不进 L10n:两侧都是已本地化好的片段(DateFormatter / ByteCountFormatter)。
    private static func snapshotTitle(_ snapshot: LyricsBackupStore.Snapshot) -> String {
        "\(snapshotDateText(snapshot.date))（\(byteText(snapshot.bytes))）…"
    }

    // 自动备份那一行的两段文字。static 是因为它们在 Menu 的 ForEach 里被调,不碰任何
    // 实例状态;跟 cacheSizeText 同一套 ByteCountFormatter 口径,免得同一个菜单里两种写法。
    //
    // 日期用 .short + .short:这几份快照全是"刚刚/今天"的量级(只留 3 份),用户要分辨的是
    // "哪一次操作",精确到分钟就够,写全年月日反而把菜单撑宽。
    private static func snapshotDateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        // 跟界面语言走(设置里可以单独选),不跟系统区域。
        formatter.locale = L10n.locale
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    private static func byteText(_ bytes: Int) -> String {
        EnrichCacheStore.byteText(Int64(bytes))
    }

    // 补/收「正在搜索歌词」占位行。根因是这个列表的数据源(EnrichCacheStore.summaries)
    // 完全来自引擎写的缓存文件——引擎联网搜索期间什么都不往文件里写(只保留
    // "搜到结果"的那次落盘,见 lyrimuse-engine/enrich.go 的守卫),所以搜索还没出结论这段窗口期,
    // 这首歌在缓存文件里压根不存在,不是"存在但没显示"。
    //
    // 修法是在 Swift 侧合成一条**不落盘、不进 raw**的临时行,只在这个视图内部存在,展示层
    // 尽量复用现有的 Summary/筛选/排序管线(而不是另起一套"占位行专用渲染"),这样它天然
    // 能被搜索框/筛选/排序接住,也天然会被「定位」找到——见下面几处对
    // `placeholderSummary` 的接线点。**不**在引擎侧提前写占位:那会把"只保留有结果
    // 的解析"这条数据完整性设计复杂化,还要处理"占位条目 vs 真实条目"两套生命周期同时存在
    // 于同一份持久化文件里的一致性问题,风险明显更高,收益(仅仅是省下这个 Swift 侧的合成
    // 步骤)配不上。
    private func refreshPlaceholder() {
        let playback = PlaybackCoordinator.shared
        // 只要歌名:引擎有歌名就解析,播放器不报歌手的(网易云云盘)也照样建条目。
        // 记录文件读不出来时不知道这首有没有,不摆「正在搜索」。
        guard !playback.title.isEmpty, store.unreadable == nil else {
            placeholderSummary = nil
            return
        }
        let key = Self.nowPlayingEntryKey(playback)
        // 缓存里已经有真实条目了(引擎搜完了,不管搜到没搜到)——占位行让位,
        // 真实那一行会随下一次 summaries 重建自然出现在列表里。
        guard !store.hasEntry(forKey: key) else {
            if placeholderSummary?.key == key { placeholderSummary = nil }
            return
        }
        // 已经是同一首歌的占位行,不用重新构造一份新实例(纯避免无意义的 diff)。
        guard placeholderSummary?.key != key else { return }
        let display = playback.artist
        let displayAlbum = LocalPlaybackSource.albumOrListed(album: playback.album, youtubeMusicAlbum: playback.youtubeMusicAlbum)
        placeholderSummary = EnrichCacheStore.Summary(
            key: key,
            artist: playback.artist,
            canonicalArtist: "",
            inferredArtist: "",
            durationSecs: EnrichCacheReader.nowPlayingSearchDurationSecs(
                key: key, artist: playback.artist, title: playback.title, album: playback.album),
            title: playback.title,
            album: playback.album,
            displayAlbum: displayAlbum,
            isListedMV: false,
            coverURL: nil,
            lyricsSource: "",
            hasWordTiming: false,
            isManual: false,
            sourceChoice: "",
            lyricsTrSource: "",
            hasTranslation: false,
            hasRomanization: false,
            hasLyrics: false,
            isInstrumental: false,
            hasPlainTextFallback: false,
            // 占位行还没有任何一轮解析,谈不上没找到的原因,也谈不上"几个源应答过"
            // (它正在搜,isSearching 那一档会先接住它)。
            missReason: nil,
            sourcesRespondedCount: 0,
            isSearching: true,
            hasDecision: false,
            // 这一行是「正在搜索这首歌的歌词」占位,磁盘上还没有它的歌词文件,
            // 缓存里也还没有这个 key(所以也没有 ts)。
            lyricsUpdatedAt: nil,
            resolvedAt: nil,
            normPrimaryArtist: toSimplified(primaryArtist(display)).lowercased(),
            normAlbum: toSimplified(displayAlbum).lowercased(),
            searchArtistLower: playback.artist.lowercased(),
            searchDisplayArtistLower: display.lowercased(),
            searchTitleLower: playback.title.lowercased(),
            searchAlbumLower: displayAlbum.lowercased()
        )
    }

    // 选中当前正在播放的这首歌(如果它已经被缓存过),scroll 时再把列表滚过去——开窗、窗口开着期间换歌只选中
    // (见 pendingAutoFocus、trackSignature 那条),侧栏「正在播放」那一行的「定位」才滚动。key 跟
    // EnrichCacheStore.splitKey 用的是同一套 "歌手|歌名|专辑" 拼法,PlaybackCoordinator
    // 转发的 artist/title/album 本来就来自 media-control/relay,跟引擎当初写入
    // 缓存时用的是同一份数据,能精确对上。找不到对应缓存条目时静默不做任何事,不弹提示——
    // 开窗自动定位场景本来就不该弹,手动点按钮那次真找不到时用户自己也看得出列表没跳。
    //
    // 只在这里读一次 PlaybackCoordinator.shared 的当前值,不声明成 @ObservedObject——
    // 那个单例还同时发布 currentLine/anchor,播放中每秒 20 次刷新(本地模式的快速
    // 计时器),整个窗口订阅它会导致 body 跟着每秒重算 20 次,把手动点选/刷新按钮的
    // 交互闷在这阵持续重渲染里,表现成"点了跟没点一样"。这里只需要调用那一刻的快照,
    // 普通函数内直接访问单例属性即可,不用建立订阅。
    private func focusCurrentlyPlaying(scroll: Bool = true) {
        let playback = PlaybackCoordinator.shared
        // key 走 nowPlayingEntryKey(悬浮窗、灵动岛读歌词时找条目的那一套,含旧规则兜底)。手拼 "artist|title|album"
        // 会漏掉清洗(cleanTag),也找不到按旧规则存着的条目:Apple Music 报的是「Dynasties and Dystopia (from the
        // series Arcane League of Legends)」,缓存里那条可能是剥掉副题的「Dynasties and Dystopia」,looseKey 只折
        // 大小写/空格/繁简、折不掉那段副题,本函数会静默返回,表现成"开窗压根没定位"。
        let normalizedKey = Self.nowPlayingEntryKey(playback)
        // 原样拼的那个仍留作第二候选:key 归一化上线前入库的老条目按未清洗的写法存着
        // (磁盘上那份 .pre-keynorm.bak 就是那次迁移留下的),迁移漏掉的个案还能靠它命中。
        let rawKey = "\(playback.artist)|\(playback.title)|\(playback.album)"
        // 先精确命中,不中再按 looseKey(小写 + 去空格 + 繁转简)兜一次。
        //
        // 缓存里的 key 是**当初写进去那一刻**播放器报的原样,而播放器报的大小写/空格
        // 会漂(如 `Prince` 可能今天报成 `PRINCE`)。精确比较落空,而且这个函数**找不到就
        // 静默返回**,看起来就像这首歌根本没被缓存过——悬浮窗和引擎都有同一道兜底,
        // 这里缺了只影响歌词管理这一处。
        let candidates = normalizedKey == rawKey ? [normalizedKey] : [normalizedKey, rawKey]
        let key: String
        // 「正在搜索」占位行也要能被定位到——它此刻就是这首歌在列表里**唯一**存在的样子,
        // 见 refreshPlaceholder() 的注释。占位行的 key 恒等于 normalizedKey,直接判等即可。
        if let exact = candidates.first(where: { candidate in
            store.summary(forKey: candidate) != nil || placeholderSummary?.key == candidate
        }) {
            key = exact
        } else {
            guard let match = candidates.lazy.compactMap({ store.key(matchingLoose: $0) }).first else { return }
            key = match
        }
        // 整体替换成这一条、不是追加:「定位」的语义是聚焦到这首歌。追加的话用户点完
        // 之后 ⌘⌫ 删的还是之前选的一堆,极易误删。走 select():正在改的那首有没保存的改动时先问,别直接换掉。
        guard select(key), scroll else { return }
        centerListRow(key)
    }

    /// 选中这一条并滚到它那一行;被搜索或筛选挡住时先清掉,同「定位」。
    private func revealInList(_ key: String) {
        guard select(key) else { return }
        if !sortedFiltered.contains(where: { $0.key == key }) {
            resetFilters()
            clearSearch()
        }
        // 等这一拍的筛选生效、列表换成全量之后再滚。
        DispatchQueue.main.async { pendingListReveal = key }
    }

    /// 把选中的那一首滚到列表中间;多选时取当前顺序里排在最前的那一首。没选中、或者选中的不在当前列表里就不动。
    private func revealSelection() {
        guard !selectedKeys.isEmpty,
              let key = sortedFiltered.first(where: { selectedKeys.contains($0.key) })?.key else { return }
        centerListRow(key)
    }

    /// 把这一行滚到列表中间。推到下一拍:这一拍里换的筛选、排序、分组要先让表格换成新数据,行号才对。行高固定,一次就落准。
    private func centerListRow(_ key: String) {
        DispatchQueue.main.async { songTable.center(key) }
    }

    /// `debug/manager-list` 的动作(`LyrimuseDeepLink.DebugCommand.managerList`):跟用户在界面上做的同一条路,做完下一拍把列表此刻的
    /// 样子记一行日志。`search:<词>` 改搜索框(照常防抖)、`sort:<排序>`、`group:on|off|toggle`、`status:<胶囊>`、
    /// `key:down|up`(往表格发一次方向键)、`select:<行>`、`locate`(同「正在播放」那一行的「定位」)、`reload`(同「刷新」)、
    /// `menu:<行>`(这一行此刻的菜单里有哪几项,不改选中、只记日志不弹出)、`rightclick:<行>`(往这一行造一次右键按下,
    /// 选中照真右键跟过去,记下菜单里有哪几项,不弹出)、`emphasize:on|off`(当作列表有键盘焦点,选中行按有焦点的样子画,
    /// 不用把窗口提到前台就能截图看配色)、`instrumental:on|off`(详情页这首标 / 撤纯音乐,同「⋯」里那一项)、
    /// `text:<正文>`(同「⋯ → 以文本方式编辑」,编辑框里的正文换成这一段;存用 `debug/window-key` 送 ⌘S)、`state`、
    /// `mode:<原文 / 译文 / 读音的 rawValue>`(同详情页那个三选一,会写进偏好)、`edit`(同「编辑歌词」)、`reading:kana|romaji`(编辑读音时那一列改假名还是罗马字)、`kanaline:<下标>|<标注文本>`
    /// (假名那一列这一行换成这段)、`save`(同「保存修改」)、`undo`(同保存后那一行的「撤销」)、
    /// `filter:<artist|album|source|kind>|<值>`(同「筛选」里选那一项,值给空的是回到「全部」)、`filter:clear`、`filter:open`(弹出「筛选」)。
    private func runDebugListOp(_ op: String) {
        let parts = op.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let arg = parts.count > 1 ? parts[1] : ""
        switch parts[0] {
        case "search": searchText = arg
        case "sort": if let option = LyricsSortOption(rawValue: arg) { sortOption = option }
        case "group": groupByAlbum = arg == "toggle" ? !groupByAlbum : arg == "on"
        case "status": if let status = LyricsManagerStatus(rawValue: arg) { statusFilter = status }
        case "key":
            guard let table = songTable.table else { break }
            let down = arg != "up"
            let scalar = UnicodeScalar(down ? NSDownArrowFunctionKey : NSUpArrowFunctionKey).map { String(Character($0)) } ?? ""
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function],
                                            timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: table.window?.windowNumber ?? 0, context: nil, characters: scalar,
                                            charactersIgnoringModifiers: scalar, isARepeat: false, keyCode: down ? 125 : 126) {
                table.keyDown(with: event)
            }
        case "select":
            let keys = groupByAlbum ? albumEntries.map(\.id) : sortedFiltered.map(\.key)
            if let row = Int(arg), keys.indices.contains(row) { _ = select(keys[row]) }
        case "locate": focusCurrentlyPlaying()
        case "instrumental":
            if let key = editingKey { Task { await setInstrumental(key, arg != "off") } }
        case "selectrows":
            let keys = sortedFiltered.map(\.key)
            let rows = arg.split(separator: ",").compactMap { Int($0) }.filter { keys.indices.contains($0) }
            listSelectionChanged(Set(rows.map { keys[$0] }))
        case "batch":
            if arg == "instrumental", selectedKeys.count > 1 { markInstrumental(selectedVisibleKeys) }
        case "text":
            beginTextEditing()
            if editMode == .text { editedLyricsBody = arg }
        case "menu":
            if let row = Int(arg) {
                let titles = songTable.menuTitles(forRow: row).joined(separator: " | ")
                editLog.notice("debug list menu row=\(row, privacy: .public) items=\(titles, privacy: .public)")
            }
        case "rightclick":
            if let row = Int(arg) {
                let titles = songTable.rightClickTitles(row: row).joined(separator: " | ")
                editLog.notice("debug list rightclick row=\(row, privacy: .public) items=\(titles, privacy: .public)")
            }
        case "emphasize":
            let on = arg != "off"
            songTable.table?.enumerateAvailableRowViews { rowView, _ in rowView.isEmphasized = on }
            if on { listEmphasis.update(selectedKeys) } else { refreshListEmphasis() }
        case "reload": refreshWithFeedback()
        case "mode": if let mode = LyricsManagerDisplayMode(rawValue: arg) { displayMode = mode }
        case "edit": beginLineEditing()
        case "reading": readingColumn = arg == "kana" ? .kana : .romaji
        case "kanaline":
            let pieces = arg.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            if pieces.count == 2, let index = Int(pieces[0]) {
                editedKanaBody = LyricsEditableLines(body: editedKanaBody).replacing(index, text: pieces[1]).joined
            }
        case "save":
            if let key = editingKey, let summary = store.summary(forKey: key) {
                Task { _ = await saveEdits(key: key, summary: summary) }
            }
        case "undo": Task { await undoDetailEdit() }
        case "filter": runDebugFilterOp(arg)
        default: break
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { logDebugListState(op) }
    }

    private func runDebugFilterOp(_ arg: String) {
        let parts = arg.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let value = parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil
        switch parts[0] {
        case "clear": resetFilters()
        case "open": showFilterPopover = true
        case "artist":
            artistFilter = value
            dropAlbumOfOtherArtist()
        case "album": albumFilter = value
        case "source": sourceFilter = value.map { .named($0) } ?? .all
        case "kind": kindFilter = value.flatMap(LyricsKind.init(rawValue:)).map { .only($0) } ?? .all
        default: break
        }
    }

    private func logDebugListState(_ op: String) {
        let keys = groupByAlbum ? albumEntries.map(\.id) : sortedFiltered.map(\.key)
        let table = songTable.table
        let visible = table.map { $0.rows(in: $0.visibleRect) } ?? NSRange(location: 0, length: 0)
        let tableSelected = table.map { Array($0.selectedRowIndexes.prefix(6)) } ?? []
        let firstSelected = keys.firstIndex { selectedKeys.contains($0) }
        let title = firstSelected.flatMap { store.summary(forKey: keys[$0])?.shownTitle } ?? ""
        let playingRow = nowPlayingKey.flatMap { key in keys.firstIndex(of: key) }
        editLog.notice("""
            debug list op=\(op, privacy: .public) rows=\(table?.numberOfRows ?? -1, privacy: .public) data=\(keys.count, privacy: .public) \
            selectedKeys=\(selectedKeys.count, privacy: .public) firstSelectedRow=\(firstSelected ?? -1, privacy: .public) \
            title=\(title, privacy: .public) tableSelected=\(String(describing: tableSelected), privacy: .public) \
            visible=\(visible.location, privacy: .public)+\(visible.length, privacy: .public) \
            nowPlayingRow=\(playingRow ?? -1, privacy: .public) focused=\(windowFrame.listHasKeyFocus, privacy: .public) \
            editMode=\(String(describing: editMode), privacy: .public) reading=\(String(describing: readingColumn), privacy: .public) \
            kana=\(String(editedKanaBody.prefix(160)), privacy: .public)
            """)
    }

    // 「正在搜索」占位行的详情——只读,不带任何编辑/删除/重新自动匹配按钮:这些操作全部
    // 直接读写 raw[key],喂一个不存在的 key 进去没有意义。等引擎写完缓存、下一次
    // reload 把这一行换成真实条目之后,点开就是正常的 detailView,不需要用户做任何事。
    //
    // 「停止搜索」按钮:这段等待没有上限(见 cancelPlaceholderSearch 的注释),没有这颗
    // 按钮用户只能干等。
    private func placeholderDetailView(_ summary: EnrichCacheStore.Summary) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .frame(height: 52)
                .background(WindowDragHandle())
            VStack(alignment: .leading, spacing: 4) {
                Text(summary.shownTitle)
                    .font(.system(size: 28, weight: .bold))
                    .lineLimit(2)
                Text(summary.artist)
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if !summary.displayAlbum.isEmpty {
                    Text(summary.displayAlbum)
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            if nowPlaying.engineNotRunning {
                // 引擎不在就没人在搜,也没人读「停止搜索」的取消信号:只说状态,给一颗翻到「权限与服务」的「打开设置」
                // (歌词引擎那一行有「启用」),同歌词窗口空状态。见 15 章决策 115。
                ContentUnavailableView {
                    Label(L10n.t("歌词引擎未运行"), systemImage: "exclamationmark.triangle")
                } actions: {
                    Button(L10n.t("打开设置")) {
                        AppActions.shared.openSettings(path: SettingsDeepLink.engineServicePath)
                    }
                    .settingsGlassButtons()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label(L10n.t("正在搜索歌词…"), systemImage: "magnifyingglass")
                } description: {
                    Text(L10n.t("首次播放，正在联网搜索歌词，完成后将自动显示"))
                } actions: {
                    Button(L10n.t("停止搜索")) { cancelPlaceholderSearch() }
                        .settingsGlassButtons()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.leading, 30)
        .padding(.trailing, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// 通知引擎"别再等这首歌的搜索结果了"。
    ///
    /// "搜索歌词中…"的等待**没有总上限**——
    /// `resolveTrackEnrichment` 内部歌词那一步有 20s 兜底,但整个函数(还跟着
    /// MusicBrainz/Apple Music/QQ 兜底封面这几步顺序网络请求)没有总超时,某一步卡住时
    /// 占位行会一直挂着,用户没有任何退出方式。
    ///
    /// 机制:写一个纯文本文件到引擎的配置目录,里面就是这首歌的缓存 key——引擎
    /// 有一个专门的后台 ticker(见 enrichcancel.go)按固定间隔检查这个文件,读到 key 就去
    /// `context.CancelFunc` 登记表里找,找到就调用,真正让还在飞的网络请求中断(不是"隔着
    /// 进程装个样子")。检查间隔意味着**不是瞬时生效**,但比完全没有退出方式好得多。
    ///
    /// App 侧不主动清空占位行,等引擎真正写完再让位:引擎现在的取消分支
    /// (`resolveEnrichAsync` 里 `ctx.Err() != nil` 那支)不再是"什么都不写",而是跟"自然
    /// 查无"走同一条落盘路径,把这一轮标记成"暂无歌词"永久写回缓存(要求:点了停止搜索,
    /// 记录不该直接消失,应该保留、标成无歌词,灵动岛/悬浮歌词也
    /// 不该继续显示搜索中)。既然缓存那边真的会有一条新记录,这里就不能再乐观地把
    /// `placeholderSummary` 清空——那样只会让这一行凭空消失,而下面 `.task` 里那个 5 秒
    /// 轮询是靠 `placeholderSummary != nil` 才会继续去问磁盘的(见那段注释),清空之后反而
    /// 没人再检查,除非用户碰巧做了别的触发 reload 的操作(换歌/重开窗口)。写完取消信号
    /// 什么都不做就够了:引擎落盘之后,现成的 5 秒轮询会自然探测到
    /// `store.hasEntry(forKey:)` 变 true,`refreshPlaceholder()` 里已有的"真实条目出现就
    /// 让位"逻辑会把这一行接手过去,变成一条正常的、标着"无歌词"的记录——不需要在这里
    /// 加任何新状态。灵动岛/桌面悬浮歌词走的是完全独立的一套刷新节奏(`LocalPlaybackSource`
    /// 的 2 秒轮询,靠 enrich 缓存文件 mtime 变化触发重读),不依赖这个窗口开不开,引擎
    /// 落盘之后它们会各自在下一拍自动从"搜索歌词中…"切到"暂无歌词",不需要额外接线。
    private func cancelPlaceholderSearch() {
        guard let key = placeholderSummary?.key else { return }
        let url = LyrimusePaths.configFile("lyrimuse-enrich-cancel-request.txt")
        FileIO.write(key, to: url)
    }

    // MARK: - 详情

    /// 右边:单曲详情、搜索中的占位、多选的批量面板,或者什么都没选时的空状态。
    @ViewBuilder
    private var detailColumn: some View {
        Group {
            if let key = singleSelectedKey, let summary = store.summary(forKey: key) {
                detailView(key: key, summary: summary)
            } else if let placeholder = placeholderSummary, singleSelectedKey == placeholder.key {
                // 占位行没有对应的 raw 条目,不能走 detailView 那整套编辑/删除/重新自动匹配——
                // 那些操作全部直接读写 raw[key]。等引擎写完缓存,下一次 reload 会让这一行自然变成真的一行。
                placeholderDetailView(placeholder)
            } else if selectedKeys.count > 1 {
                batchSelectionPanel
            } else {
                VStack(spacing: 0) {
                    Color.clear
                        .frame(height: 52)
                        .background(WindowDragHandle())
                    ContentUnavailableView(L10n.t("从左侧选择一首歌曲"), systemImage: "text.quote")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        // 跟侧栏的「清空全部缓存」、List 上的「删除」、根上那几个确认框分处不同层级,不叠在同一条修饰符链上。
        .confirmationDialog(
            L10n.t("要放弃对歌词的修改吗？"),
            isPresented: $showDiscardEditConfirm,
            titleVisibility: .visible
        ) {
            Button(L10n.t("放弃修改"), role: .destructive) { discardEdits() }
            Button(L10n.t("继续编辑"), role: .cancel) {}
        }
        .alert(unsavedEditTitle, isPresented: $showUnsavedEditAlert) {
            Button(L10n.t("保存")) { saveThenSwitch() }
            Button(L10n.t("不保存"), role: .destructive) {
                let next = pendingSelection
                pendingSelection = nil
                discardEdits()
                if let next { selectedKeys = next }
            }
            Button(L10n.t("取消"), role: .cancel) { pendingSelection = nil }
        } message: {
            Text(L10n.t("切换到其他歌曲前是否保存修改？"))
        }
    }

    private var unsavedEditTitle: String {
        let title = editingKey.flatMap { store.summary(forKey: $0) }?.shownTitle ?? ""
        return String(format: L10n.t("「%@」有未保存的修改"), title)
    }

    private func saveThenSwitch() {
        let next = pendingSelection
        pendingSelection = nil
        guard let key = editingKey, let summary = store.summary(forKey: key) else { return }
        Task {
            guard await saveEdits(key: key, summary: summary) else { return }
            endEditing()
            if let next { selectedKeys = next }
        }
    }

    @ViewBuilder
    private func detailView(key: String, summary: EnrichCacheStore.Summary) -> some View {
        songPage(key: key, summary: summary)
            // 歌词文件拖到详情页上:同「⋯」里的「导入歌词文件…」。编辑中、正在重新匹配时不收。
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                guard !files.isEmpty, editMode == .preview, rematchRunningKey == nil else { return false }
                importLyricsFiles(files, summary)
                return true
            }
            // 详情页卸载再装回来(全选、多选之后又点回一首)时 onChange(of: key) 不触发,在这里收口:还是正在改的那首、
            // 又有没保存的改动,缓冲原样留着;换成了别的歌,loadDetail 会把上一首的编辑状态一起收掉。
            .onAppear {
                if editingKey == key, isEditorDirty { return }
                loadDetail(key: key)
            }
            // 引擎期间改了这首(补了机翻、重新打分换了词、别处采纳了候选):用户没动过编辑缓冲就跟着换成盘上的新内容,
            // 免得看着旧的、存的时候又拿旧的比。动过就不碰,保存时再按格合并(见 saveEdits)。
            // 正文读不回来的那首不跟:每次重读都要在主线程上把整份主缓存再解一遍去碰运气,重新选中它再试。
            .onChange(of: store.summariesGeneration) { _, _ in
                if editingKey == key, !isEditorDirty, !detailIncomplete { loadDetail(key: key) }
            }
            // 同组写法、偏移兄弟取自读取器(EnrichCacheReader),它比歌词管理自己的快照晚一拍:跟着快照重载的那一刻可能还是旧的一版,
            // 解到新的一版再取一次(见 08 章决策 71)。
            .onReceive(LocalPlaybackSource.shared.$enrichContentVersion.removeDuplicates().dropFirst()) { _ in
                guard editingKey == key else { return }
                refreshReaderDerivedDetail(key: key)
            }
            // 设置里开关读音的文字种类:预览按盘上内容重算带读音那份。$romanizationScripts 在赋值前推送,新值要传进去。
            .onReceive(LocalPlaybackSource.shared.$romanizationScripts.removeDuplicates().dropFirst()) { scripts in
                guard editingKey == key else { return }
                refreshPreviewRows(key: key, summary: summary, lyrics: loadedLyrics, yrc: loadedYRC, tr: loadedTr, roma: loadedRoma,
                                   scripts: scripts)
            }
            .onReceive(LocalPlaybackSource.shared.$japaneseReading.removeDuplicates().dropFirst()) { reading in
                guard editingKey == key else { return }
                refreshPreviewRows(key: key, summary: summary, lyrics: loadedLyrics, yrc: loadedYRC, tr: loadedTr, roma: loadedRoma,
                                   reading: reading)
            }
            .onChange(of: key) { _, newKey in
                store.dismissEditError()
                endEditing()
                // 经 preloadDetail 换过来的已经载好了。
                if editingKey != newKey { loadDetail(key: newKey) }
                // 换歌就把上一首的进行中/结果状态收掉,并叫引擎停掉那一轮(它的结果已经没人要了)。
                // rematchGeneration 换代顺带让在飞的那一轮的轮询和收尾全部失效。
                if rematchRunningKey != nil {
                    rematchGeneration += 1
                    rematchRunningKey = nil
                    if let id = rematchRequestID { LyricsRematch.cancel(id: id) }
                }
                rematchResult = nil
                dropDetailEcho()
            }
            // 进编辑之后 ⌘Z 归编辑框:「撤销」作废。
            .onChange(of: editMode) { _, mode in
                if mode != .preview { detailUndo = nil }
            }
            // 编辑用的正文 ↔ 完整原文,四对两条 onChange 互不打圈,理由见 LyricsBodyEdit 头注:外部写进来的完整原文
            // (换曲 / 采纳候选 / 重新匹配)才重算正文;正文拼回去的那次(值恰好等于 reassembled)跳过,不然用户敲的
            // 回车会被归一化吃掉。预览时正文不往回写:编辑框不在,正文变了只会是重载那一刻留下的旧值,写回去会把盘上
            // 刚换的完整原文改掉、两边来回翻;进编辑时按完整原文重拆(discardStalePreviewBuffer)。见 11 章决策 139。
            .onChange(of: editedLyrics, initial: true) { _, raw in
                if raw == lyricsBodyEdit.reassembled(body: editedLyricsBody) { return }
                lyricsBodyEdit = LyricsBodyEdit(lyrics: raw, title: summary.title, artist: summary.artist)
                editedLyricsBody = lyricsBodyEdit.body
            }
            .onChange(of: editedLyricsBody) { _, newBody in
                let full = lyricsBodyEdit.reassembled(body: newBody)
                guard full != editedLyrics else { return }
                if editMode == .preview {
                    logPreviewBufferWrite("lyrics", key: key, edit: lyricsBodyEdit, body: newBody)
                    return
                }
                editedLyrics = full
            }
            .onChange(of: editedWordText, initial: true) { _, raw in
                if raw == wordBodyEdit.reassembled(body: editedWordBody) { return }
                wordBodyEdit = LyricsBodyEdit(lyrics: raw, title: summary.title, artist: summary.artist)
                editedWordBody = wordBodyEdit.body
            }
            .onChange(of: editedWordBody) { _, newBody in
                let full = wordBodyEdit.reassembled(body: newBody)
                guard full != editedWordText else { return }
                if editMode == .preview {
                    logPreviewBufferWrite("word", key: key, edit: wordBodyEdit, body: newBody)
                    return
                }
                editedWordText = full
            }
            .onChange(of: editedTr, initial: true) { _, raw in
                if raw == trBodyEdit.reassembled(body: editedTrBody) { return }
                trBodyEdit = LyricsBodyEdit(lyrics: raw, title: summary.title, artist: summary.artist)
                editedTrBody = trBodyEdit.body
            }
            .onChange(of: editedTrBody) { _, newBody in
                let full = trBodyEdit.reassembled(body: newBody)
                guard full != editedTr else { return }
                if editMode == .preview {
                    logPreviewBufferWrite("tr", key: key, edit: trBodyEdit, body: newBody)
                    return
                }
                editedTr = full
            }
            .onChange(of: editedRoma, initial: true) { _, raw in
                if raw == romaBodyEdit.reassembled(body: editedRomaBody) { return }
                romaBodyEdit = LyricsBodyEdit(lyrics: raw, title: summary.title, artist: summary.artist)
                editedRomaBody = romaBodyEdit.body
            }
            .onChange(of: editedRomaBody) { _, newBody in
                let full = romaBodyEdit.reassembled(body: newBody)
                guard full != editedRoma else { return }
                if editMode == .preview {
                    logPreviewBufferWrite("roma", key: key, edit: romaBodyEdit, body: newBody)
                    return
                }
                editedRoma = full
            }
            // 两个面板的内容都把状态写进捕获列表:只在闭包里读的话这一页不依赖它们,跟着开关一起赋的新值第一次打开时取不到,
            // 决策面板先显示成「无法读取」。
            .sheet(isPresented: $showDecisionSheet, onDismiss: { decisionSlots = nil }) { [decisionSlots] in
                // 按钮只在 hasDecision 时出现,两槽在 presentDecision 里解好。都解不出来(存档坏了、格式对不上)时给一页
                // 带「完成」的说明,别弹一张空白、关不掉的面板。
                if let slots = decisionSlots, slots.key == key, slots.latest != nil || slots.applied != nil {
                    LyricsDecisionSheet(summary: summary, latest: slots.latest, applied: slots.applied,
                                        fullScan: fullScanState)
                } else {
                    DecisionUnavailableSheet()
                }
            }
            .sheet(isPresented: $showSongVersions, onDismiss: { songVersionsShowEvidence = false; songVersionsCompare = nil }) { [songVersionsShowEvidence, songVersionsCompare] in
                SongVersionsSheet(summary: summary, onOpen: { other in revealInList(other) }, showEvidence: songVersionsShowEvidence,
                                  compareKey: songVersionsCompare)
            }
            // 「搜索歌词…」窗口里采纳了候选:详情正开着这首、编辑框没有没保存的改动时按盘上刚落下的那份重载(内容指纹变了,
            // 偏移也跟着换),再闪一下「已保存」。有没保存的改动时不动,保存时按格合并,同 finishRematch。
            .onReceive(AppActions.shared.lyricsSearchApplied) { key in
                if detailUndo?.key == key { dropDetailEcho() }
                guard editingKey == key, !isEditorDirty else { return }
                loadDetail(key: key)
                flashSaveEditFeedback()
            }
            // 窗口里「重新自动匹配」有了结论:列表重读,结论挂在详情页那一行,同详情页那颗按钮。这边自己正在匹配另一首时
            // 只重读,不动那一行的状态。
            .onReceive(AppActions.shared.lyricsSearchRematched) { result in
                Task {
                    await store.reload(onlyIfChanged: true)
                    guard rematchRunningKey == nil || rematchRunningKey == result.key else { return }
                    finishRematch(key: result.key, line: result.line)
                }
            }
    }

    /// 闪一下「已保存」:「保存修改」和「搜索歌词…」窗口里采纳成功后都用它(showSaveEditFeedback)。
    private func flashSaveEditFeedback() {
        Task {
            withAnimation { showSaveEditFeedback = true }
            try? await Task.sleep(for: .seconds(1))
            withAnimation { showSaveEditFeedback = false }
        }
    }
    /// 一首歌的详情页:头部铺封面氛围,下面是概况,再往下按这首的情况是预览 / 编辑、缺歌词的说明、纯音乐或纯文本。
    private func songPage(key: String, summary: EnrichCacheStore.Summary) -> some View {
        ZStack(alignment: .top) {
            // 正在放的这首用播放器给的那张封面:随时都在,也比缓存里的缩略图清楚。
            LyricsManagerAmbience(url: summary.coverURL, image: summary.key == nowPlayingKey ? nowPlaying.artwork : nil)
            VStack(alignment: .leading, spacing: 0) {
                detailTopBar(summary)
                headerBlock(summary)
                factsRow(summary)
                    .padding(.top, 16)
                // 故意不放进顶上那排按钮:一句长文案会把按钮排挤窄,转圈出现/消失也会让整排跳一下。
                if rematchRunningKey == key || rematchResult?.key == key || detailEcho?.key == key {
                    rematchStatusRow(key: key, summary: summary)
                        .padding(.top, 10)
                }
                if manualConflictKeys.count > 1 {
                    manualConflictRow(key: key)
                        .padding(.top, 10)
                }
                pageBody(key: key, summary: summary)
            }
            .padding(.leading, 30)
            .padding(.trailing, 22)
        }
        .overlay(alignment: .bottom) {
            if editMode != .preview {
                saveBar(key: key, summary: summary)
                    .padding(.horizontal, 30)
                    .padding(.bottom, 22)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: editMode)
    }

    /// 右上角那排按钮。放不下时收成只有图标(悬停说明、无障碍标签照留)。背后垫拖拽区:这一行在标题栏那一截里。
    private func detailTopBar(_ summary: EnrichCacheStore.Summary) -> some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            ViewThatFits(in: .horizontal) {
                topBarButtons(summary, iconOnly: false)
                topBarButtons(summary, iconOnly: true)
            }
        }
        .frame(height: 52)
        .background(WindowDragHandle())
    }

    private func topBarButtons(_ summary: EnrichCacheStore.Summary, iconOnly: Bool) -> some View {
        HStack(spacing: 8) {
            // 「重新自动匹配」——请引擎按自动解析那套规则重跑一轮、直接采用算法选出的那一份。文案刻意不写「智能」:
            // 那是设置页「匹配算法」的一个具体档位,真正的冠军由引擎按用户选的那一档算。编辑中、自动匹配在跑时点不了。
            Button {
                Task { await runRematch(key: summary.key) }
            } label: {
                topBarLabel(L10n.t("重新自动匹配"), icon: "wand.and.stars", iconOnly: iconOnly)
            }
            .disabled(rematchBlocked || editMode != .preview)
            .help(L10n.t("重新联网匹配，直接采用算法选出的结果，依据设置中的「匹配算法」"))
            // 自动匹配飞行途中不从这里开「搜索歌词…」窗口:在窗口里采纳的那份会让这一轮作废(引擎见到期间改过就不写)。
            Button {
                openSearchWindow(summary)
            } label: {
                topBarLabel(L10n.t("搜索候选歌词"), icon: "magnifyingglass", iconOnly: iconOnly)
            }
            .disabled(rematchRunningKey != nil || editMode != .preview)
            .help(L10n.t("联网搜索候选歌词"))
            // 「解析决策」只在有存档时才出现(老条目没有)。
            if summary.hasDecision {
                Button {
                    presentDecision(for: summary.key)
                } label: {
                    topBarLabel(L10n.t("解析决策"), icon: "list.number", iconOnly: iconOnly)
                }
                .help(L10n.t("查看选用这份歌词的依据：当时的候选、得分与淘汰原因"))
            }
            moreMenuButton(summary)
        }
        .settingsGlassButtons()
        .fixedSize()
    }

    /// 右上角「⋯」,跟旁边的玻璃按钮同高同样式(见 11 章决策 68)。
    private func moreMenuButton(_ summary: EnrichCacheStore.Summary) -> some View {
        Menu {
            // 同列表那颗「⋯」:macOS 27 要声明图标和文字都要。
            detailMoreMenu(summary).labelStyle(.titleAndIcon)
        } label: {
            Text(Image(systemName: "ellipsis"))
        }
        .menuIndicator(.hidden)
        .settingsGlassMenu(help: L10n.t("更多"))
        .accessibilityLabel(L10n.t("更多"))
        .modifier(writebackHooks(summary))
    }

    /// 「写入歌曲文件」挂在「⋯」上的几样:正在放的文件换了就重查(菜单项灰不灰),确认框、失败框,`debug/lyrics-writeback`。
    private func writebackHooks(_ summary: EnrichCacheStore.Summary) -> LyricsWritebackHooks {
        LyricsWritebackHooks(
            controller: writeback,
            probePath: summary.key == nowPlayingKey && summary.hasLyrics && !summary.isInstrumental
                ? nowPlayingLocalFile.current?.path : nil,
            begin: { beginWriteback(summary) })
    }

    private func beginWriteback(_ summary: EnrichCacheStore.Summary) {
        guard summary.key == nowPlayingKey else {
            writeback.failure = L10n.t(LyricsWriteback.reasonKey(.notPlayingLocalFile))
            return
        }
        let file = nowPlayingLocalFile.current
        Task { await writeback.begin(key: summary.key, file: file) }
    }

    @ViewBuilder
    private func topBarLabel(_ title: String, icon: String, iconOnly: Bool) -> some View {
        if iconOnly {
            Image(systemName: icon)
                .accessibilityLabel(title)
        } else {
            Label(title, systemImage: icon)
        }
    }

    /// 同一首歌有几份内容不同的手改:引擎不替用户选,同一首歌的其他写法不跟着任何一份同步。列出另外几份(点了选中那条);
    /// 这一条本身是其中一份时多一颗「统一用这一份…」(先确认,见 18 章决策 31)。
    private func manualConflictRow(key: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.bubble")
                .foregroundStyle(LyricsFeatureTint.manual)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(String(format: L10n.t("这首歌曲有 %d 份内容不同的人工修正歌词；同曲条目暂不与其中任何一份同步"),
                            manualConflictKeys.count))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                SettingsFlowRow(spacing: 8) {
                    if manualConflictKeys.contains(key) {
                        Button(L10n.t("统一使用此版本…")) { confirmManualConflict = true }
                            .disabled(editMode != .preview)
                            .settingsGlassButtons()
                            .buttonBorderShape(.capsule)
                    }
                    ForEach(manualConflictKeys.filter { $0 != key }, id: \.self) { other in
                        Button(String(format: L10n.t("查看「%@」"), writingDisplayName(other))) { _ = select(other) }
                            .buttonStyle(.link)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(LyricsFeatureTint.manual.opacity(0.08)))
        .alert(L10n.t("统一使用这份修正后的歌词？"), isPresented: $confirmManualConflict) {
            Button(L10n.t("统一使用")) { Task { await store.resolveManualConflict(key: key) } }
            Button(L10n.t("取消"), role: .cancel) {}
        } message: {
            Text(L10n.t("这首歌曲的其他修正版本将替换为此版本，同曲条目也将使用此版本。被替换的歌词将另存备份"))
        }
    }

    /// 「⋯」:标 / 撤纯音乐、拷贝歌名与歌手、以文本方式编辑、用外部编辑器改、在访达中显示,删除。
    @ViewBuilder
    private func detailMoreMenu(_ summary: EnrichCacheStore.Summary) -> some View {
        // 「标为纯音乐」/「取消纯音乐标记」:有没有歌词都能标。标上之后各处不显示歌词,引擎也不再自动搜;
        // 歌词留在条目里,撤掉就回来(见 EnrichCacheStore.setInstrumental)。搜索候选歌词面板标题栏有同一对动作。
        // 编辑中点不了:保存修改时引擎见到有词就撤掉标记。
        let groupNote = instrumentalFollowsGroup ? L10n.t("；共用歌词的同曲条目也将一并更改") : ""
        if summary.isInstrumental {
            Button(L10n.t("取消纯音乐标记"), systemImage: "pianokeys.inverse") { Task { await setInstrumental(summary.key, false) } }
                .help(L10n.t("取消「纯音乐」标记：已有歌词的恢复显示，无歌词的重新加入自动匹配队列") + groupNote)
                .disabled(editMode != .preview)
        } else {
            Button(L10n.t("标为纯音乐"), systemImage: "pianokeys") { Task { await setInstrumental(summary.key, true) } }
                .help(L10n.t("按纯音乐处理：不显示歌词，也不自动搜索；原有歌词将保留，取消标记即可恢复") + groupNote)
                .disabled(editMode != .preview)
        }
        Button(L10n.t("导入歌词文件…"), systemImage: "square.and.arrow.down") { importLyricsFiles([], summary) }
            .disabled(rematchRunningKey != nil || editMode != .preview)
            .help(L10n.t("选择本机的歌词文件，预览后再决定是否采用"))
        Button(L10n.t("拷贝歌名与歌手"), systemImage: "doc.on.doc") { copySongName(summary) }
        // 「同一首歌的其他写法」:这条写法有实体 id 才有(实体表开关关着、还没建过表时没有),见 18 章决策 28。
        if store.songMembership(forKey: summary.key) != nil {
            Button(L10n.t("同曲条目…"), systemImage: "square.stack") { showSongVersions = true }
                .help(L10n.t("查看识别为同一首歌的其他条目，可拆分误识别的条目"))
        }
        if summary.hasLyrics && !summary.isInstrumental {
            Divider()
            Button(L10n.t("以文本方式编辑"), systemImage: "doc.plaintext") { beginTextEditing() }
                .disabled(!(canEditLyrics || editMode == .lines))
            Button(L10n.t("在外部编辑器中编辑歌词"), systemImage: "square.and.pencil") {
                LyricsExternalEditor.shared.open(artist: summary.artist, title: summary.shownTitle, album: summary.album, key: summary.key)
            }
            Button(L10n.t("在访达中显示歌词文件"), systemImage: "folder") { revealLyricsFile(summary.key) }
            // 只有正在放的、写回支持格式的本地文件能写,别的灰掉、悬停说原因(LyricsWriteback.unavailable)。
            let writebackReason = writeback.unavailable(isNowPlaying: summary.key == nowPlayingKey, file: nowPlayingLocalFile.current)
            Button(L10n.t("写入歌曲文件…"), systemImage: "arrow.down.doc") { beginWriteback(summary) }
                .disabled(writebackReason != nil || writeback.busy || editMode != .preview)
                .help(writebackReason.map { L10n.t(LyricsWriteback.reasonKey($0)) } ?? L10n.t("把这首歌词写进正在播放的歌曲文件"))
        }
        Divider()
        Button(L10n.t("删除本地记录…"), systemImage: "trash", role: .destructive) { requestDelete([summary.key]) }
    }

    /// 封面 + 歌名 / 歌手 / 专辑 + 一排标签。
    private func headerBlock(_ summary: EnrichCacheStore.Summary) -> some View {
        HStack(alignment: .top, spacing: 20) {
            LyricsManagerCover(url: summary.coverURL, image: summary.key == nowPlayingKey ? nowPlaying.artwork : nil,
                               size: 128, radius: 14)
                .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
            VStack(alignment: .leading, spacing: 4) {
                // 别加 .textSelection(.enabled):这一行会整行上下颠倒,复制歌名走右键菜单(见 11 章决策 116)。
                Text(summary.shownTitle)
                    .font(.system(size: 28, weight: .bold))
                    .lineLimit(2)
                    .actionContextMenu {
                        Button(L10n.t("拷贝"), systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(summary.shownTitle, forType: .string)
                        }
                    }
                Text(summary.shownArtist.isEmpty ? L10n.t("未知歌手") : summary.shownArtist)
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .help(summary.artist.isEmpty && !summary.inferredArtist.isEmpty ? L10n.t("播放器未提供歌手，按歌名和时长推断") : "")
                if !summary.displayAlbum.isEmpty || summary.isListedMV {
                    Text(summary.isListedMV ? L10n.t("MV") : albumDisplay(summary.displayAlbum))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                // 播放器原样报的写法跟上面的名字(写法键)不一样时才有;悬停列出各播放器的(18 章决策 50)。
                if let first = summary.reportedNames.first {
                    Text(String(format: L10n.t("播放器原始写法：%@"), SongVersionsSheet.reportedLine(first)))
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .help(summary.reportedNames.map(SongVersionsSheet.reportedLine).joined(separator: "\n"))
                }
                headerTags(summary)
                    .padding(.top, 8)
                if let credit = summary.lyricsCredit {
                    LyricsCreditView(credit: credit)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.top, 6)
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// 正在播放、来源、逐字 / 整行、译文、读音、人工修正、已校准,没词的那几档。来源用全局那份 sourceColor,其余标签的颜色读
    /// LyricsFeatureTint,跟列表行、搜索候选歌词面板同一份(见 11 章决策 79)。
    private func headerTags(_ summary: EnrichCacheStore.Summary) -> some View {
        SettingsFlowRow(spacing: 6) {
            if summary.key == nowPlayingKey {
                LyricsManagerTag(icon: "waveform", text: L10n.t("正在播放"), tint: .accentColor)
            }
            if !summary.lyricsSource.isEmpty {
                // 要链回的源(`LyricsSourceLink.pageHosts`)存了歌词页时,胶囊带「↗」、点了用默认浏览器打开它;别的源照旧只是标签。
                if let link = LyricsSourceLink.url(source: summary.lyricsSource, stored: summary.lyricsSourceURL) {
                    Button {
                        LyricsSourceLinkOpener.open(link)
                    } label: {
                        LyricsManagerTag(icon: "arrow.down.circle", text: sourceDisplayName(summary.lyricsSource) + " ↗",
                                         tint: sourceColor(summary.lyricsSource))
                    }
                    .buttonStyle(.plain)
                    .onHover { inside in
                        if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                    }
                    .help(LyricsSourceLinkOpener.help(source: summary.lyricsSource))
                } else {
                    LyricsManagerTag(icon: "arrow.down.circle", text: sourceDisplayName(summary.lyricsSource),
                                     tint: sourceColor(summary.lyricsSource))
                        .help(sourceHelpText(summary.lyricsSource))
                }
                if sourceIsCustom(summary.lyricsSource) { LyricPluginCustomBadge() }
            }
            // hasWordTiming 在"完全没有歌词"时也是 false,不加 hasLyrics 这道闸的话无歌词的条目会显示一个像真结论的「整行时间轴」。
            if summary.hasLyrics && !summary.isInstrumental {
                LyricsManagerTag(icon: summary.hasWordTiming ? "text.word.spacing" : "text.alignleft",
                                 text: summary.hasWordTiming ? L10n.t("逐字时间轴") : L10n.t("整行时间轴"),
                                 tint: summary.hasWordTiming ? LyricsFeatureTint.wordTiming : .secondary)
            }
            // 机翻的译文单独标出来,不让它冒充歌词源自带的社区翻译。
            if summary.hasTranslation {
                if summary.lyricsTrSource == LyricsTranslationSource.machineSentinel {
                    LyricsManagerTag(icon: "character.book.closed", text: L10n.t("机器翻译"), tint: LyricsFeatureTint.machineTranslation)
                } else {
                    LyricsManagerTag(icon: "character.book.closed", text: L10n.t("译文"), tint: LyricsFeatureTint.translation)
                }
            }
            // 读音存着、但这首的语言没在「标注读音的语言」里开时,各处都不显示:写「已缓存读音」,别说成有读音。
            if summary.hasRomanization || romanizationAvailable {
                LyricsManagerTag(icon: "textformat.abc", text: romanizationAvailable ? L10n.t("读音") : L10n.t("已缓存读音"),
                                 tint: romanizationAvailable ? LyricsFeatureTint.romanization : .secondary, latinIcon: true)
            }
            // 手动选定:采纳候选时留下的指纹跟此刻载入的正文对得上才标(ManualPickLock.mark),开着「锁定手选歌词」采纳的
            // 也置了 manual_lyrics,标成「手动选定 · 已锁定」,不再说成「人工修正」。
            let pick = summary.manualOrigin.isEmpty && editingKey == summary.key
                ? ManualPickLock.mark(sha: summary.manualPickSHA, lyrics: loadedLyrics, manualLyrics: summary.isManual)
                : .none
            if let text = pick.badgeText {
                LyricsManagerTag(icon: pick.badgeIcon, text: text, tint: LyricsFeatureTint.manualPick)
                    .help(pick.badgeHelp)
            } else if summary.isManualOriginal {
                LyricsManagerTag(icon: "pencil.circle.fill", text: L10n.t("人工修正"), tint: LyricsFeatureTint.manual)
            } else if summary.isManual {
                LyricsManagerTag(icon: "pencil.circle", text: L10n.t("沿用同曲条目的修正"), tint: LyricsFeatureTint.manual)
                    .help(String(format: L10n.t("这份歌词沿用同曲条目「%@」的人工修正，该条目修改时此处同步更新；直接编辑此条目将使其成为独立的修正"),
                                 writingDisplayName(summary.manualOrigin)))
            }
            if isLowConfidence(summary) {
                LyricsManagerTag(icon: "questionmark.circle", text: L10n.t("低可信"), tint: LyricsFeatureTint.lowConfidence)
            }
            // 「来源已选定」:这个字段已经没有写入方,引擎每次启动都会把存量转成 manual_pick_sha;读取侧整套跟引擎一起删,
            // 在那之前照常显示。
            if !summary.sourceChoice.isEmpty {
                LyricsManagerTag(icon: "pin.circle.fill",
                                 text: String(format: L10n.t("来源已选定：%@"), sourceDisplayName(summary.sourceChoice)),
                                 tint: LyricsFeatureTint.sourceChoice)
            }
            // 「已校准」带一个看不见的副作用:引擎从此不再自动给这首歌重选歌词源(见 LyricsPinStore),必须显式标出来。
            if pins.isPinned(summary.key) {
                LyricsManagerTag(icon: "timer", text: L10n.t("已校准"), tint: LyricsFeatureTint.pinned)
            }
            // 标了纯音乐的条目存着歌词也显示「纯音乐」,跟列表行同一口径(各处按纯音乐显示,见 LyricsKind.instrumental)。
            if !summary.hasLyrics || summary.isInstrumental {
                if summary.isInstrumental {
                    LyricsManagerTag(icon: "waveform", text: L10n.t("纯音乐"))
                } else if summary.hasPlainTextFallback {
                    LyricsManagerTag(icon: "text.quote", text: L10n.t("仅纯文本"), tint: LyricsFeatureTint.plainTextOnly)
                } else if summary.missReason == .noReply {
                    LyricsManagerTag(icon: "antenna.radiowaves.left.and.right.slash", text: L10n.t("本轮无歌词源应答"))
                } else if summary.missReason == .listed {
                    LyricsManagerTag(icon: "music.note", text: L10n.t("已收录、无歌词"))
                } else {
                    LyricsManagerTag(icon: "text.badge.xmark", text: L10n.t("无歌词"), tint: LyricsFeatureTint.noLyrics)
                }
            }
        }
    }

    /// 取走要弹的面板(`AppActions.requestLyricsManagerSheet`)。已经开着别的面板时不弹,请求作废。
    private func consumeLyricsManagerSheetRequest() {
        guard let pending = AppActions.shared.pendingLyricsManagerSheet else { return }
        AppActions.shared.pendingLyricsManagerSheet = nil
        guard Date().timeIntervalSince(pending.at) < 60, batchImportRequest == nil, !showImportLibrary,
              !windowFrame.hasAttachedSheet else { return }
        switch pending.request {
        case let .importFolder(url): batchImportRequest = LyricsBatchImportRequest(folder: url)
        case .importLibrary: showImportLibrary = true
        case let .decision(key):
            if let key = key ?? singleSelectedKey { openDecision(for: key) }
        }
    }

    /// 链接要的「同曲条目」面板:带了写法键先选中那一条,没带就是详情页正显示的那条;条件跟「⋯」里那一项一样(这条有实体 id)。
    /// 取了就清,开没开成都一样;信箱只认 60 秒内的请求。有没保存的修改时 select 先问一句,这一下不开面板。开着别的面板时不动,
    /// 免得换掉它底下那一条;开着的就是同曲条目时换成链接要的那一首。
    private func consumeSongVersionsRequest() {
        guard let request = AppActions.shared.pendingSongVersions else { return }
        AppActions.shared.pendingSongVersions = nil
        guard showSongVersions || !windowFrame.hasAttachedSheet,
              Date().timeIntervalSince(request.at) < 60, let key = request.key ?? singleSelectedKey,
              store.summary(forKey: key) != nil, store.songMembership(forKey: key) != nil, select(key) else { return }
        songVersionsShowEvidence = request.showEvidence
        songVersionsCompare = request.compare
        showSongVersions = true
    }

    /// 头部下面那行概况:同一首歌有几种写法(点开「同一首歌的其他写法」)、时长、歌词更新时间(没词的写解析时间)、当初几个源
    /// 应答选了谁(见 11 章决策 76)。
    private func factsRow(_ summary: EnrichCacheStore.Summary) -> some View {
        SettingsFlowRow(spacing: 18) {
            // 认进同一首歌的写法不止这一条时露在外面;只有这一条(含拆开过的)从「⋯」里进(18 章决策 41)。
            let versions = store.songVersionCount(forKey: summary.key)
            if versions > 1 {
                Button { showSongVersions = true } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "square.stack")
                            .font(.system(size: 11))
                        Text(String(format: L10n.t("同曲条目 %d"), versions)).lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.accentColor)
                    .fixedSize()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.glassIcon())
                .help(L10n.t("查看识别为同一首歌的其他条目，可拆分误识别的条目"))
            }
            if summary.durationSecs > 0 {
                LyricsManagerFact(icon: "clock",
                                  text: String(format: L10n.t("时长 %@"), Self.durationText(summary.durationSecs)))
            }
            if let updated = summary.lyricsUpdatedAt {
                LyricsManagerFact(icon: "arrow.clockwise",
                                  text: String(format: L10n.t("歌词更新于 %@"), Self.dayText(updated)))
            } else if let resolved = summary.resolvedAt {
                LyricsManagerFact(icon: "calendar", text: String(format: L10n.t("上次解析于 %@"), Self.dayText(resolved)))
            }
            // 这个数为 0 是老条目没这个字段,不是"零个源应答",不显示。
            if summary.hasDecision, summary.hasLyrics, summary.sourcesRespondedCount > 0, !summary.lyricsSource.isEmpty {
                LyricsManagerFact(icon: "checkmark.seal",
                                  text: String(format: L10n.plural("解析时 %1$@ 个源应答，选用「%2$@」", count: summary.sourcesRespondedCount),
                                               "\(summary.sourcesRespondedCount)", sourceDisplayName(summary.lyricsSource)))
            }
            if summary.hasLyrics, !summary.isInstrumental {
                let versions = store.playerLyricsVersions(for: summary.key)
                ForEach(versions.keys.sorted(), id: \.self) { bundleID in
                    if let v = versions[bundleID] {
                        LyricsManagerFact(icon: "arrow.triangle.swap",
                                          text: playerLyricsVersionText(bundleID: bundleID, source: v.source, shiftMs: v.shiftMs))
                            .help(L10n.t("这个播放器放的是另一个母版，换用它自家平台的歌词才对得上"))
                    }
                }
            }
        }
    }

    /// 同 `LyricsCandidateDuration.clock`:不足一秒的舍去,跟歌词窗口写的时长一致。
    private static func durationText(_ seconds: Double) -> String {
        LyricsCandidateDuration.clock(seconds)
    }

    /// 「10 月 6 日」这种写法,不是今年的带上年份;跟界面语言走。
    private static func dayText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        let sameYear = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
        formatter.setLocalizedDateFormatFromTemplate(sameYear ? "MMMd" : "yMMMd")
        return formatter.string(from: date)
    }

    /// 头部以下:有词的是控制行 + 预览 / 编辑;纯音乐、只有纯文本、缺歌词的各有一页说明。
    @ViewBuilder
    private func pageBody(key: String, summary: EnrichCacheStore.Summary) -> some View {
        if summary.isInstrumental {
            Divider().padding(.top, 18)
            instrumentalState(summary)
        } else if !summary.hasLyrics {
            Divider().padding(.top, 18)
            if summary.hasPlainTextFallback {
                plainTextState(summary)
            } else {
                missingState(summary)
            }
        } else {
            controlsRow(summary)
                .padding(.top, 16)
            notices(summary)
            Divider().padding(.top, 14)
            lyricsArea(summary)
        }
    }

    /// 时间轴偏移、原文 / 译文 / 读音、跟随播放,右边「编辑歌词」。放不下时左边那几样折行、三选一换短档名;
    /// 左边最宽那一样都放不下时「编辑歌词」单占一行(见 11 章决策 184)。
    private func controlsRow(_ summary: EnrichCacheStore.Summary) -> some View {
        SettingsTrailingAccessoryRow(spacing: 28, lineSpacing: 10) {
            SettingsFlowRow(spacing: 10, centersRowItems: true) {
                LyricsManagerOffsetControl(
                    text: $editedOffsetSeconds,
                    isNonZero: LyricsOffsetStore.shared.offset(forKey: currentOffsetKey(summary), siblings: offsetSiblings) != 0,
                    borrowedFrom: offsetBorrowedFrom,
                    stepText: AppSettings.formattedSeconds(ms: AppSettings.shared.lyricsOffsetStepMs),
                    onStep: { direction in nudgeOffset(summary, direction: direction) },
                    onSubmit: { applyOffsetEdit(summary) },
                    onReset: { resetOffsetEdit(summary) })
                    // 正文读不回来时偏移键没有指纹,存不下,同保存那颗一起禁掉。
                    .disabled(editMode != .preview || detailIncomplete)
                LyricsManagerModePicker(mode: $displayMode,
                                        shown: effectiveDisplayMode(summary),
                                        isAvailable: { isDisplayModeAvailable($0, summary) },
                                        unavailableHelp: { unavailableModeHelp($0, summary) })
                if summary.key == nowPlayingKey && editMode == .preview {
                    LyricsManagerFollowButton(follow: $followPlayback)
                }
            }
            if editMode == .preview {
                Button {
                    beginLineEditing()
                } label: {
                    Label(L10n.t("编辑歌词"), systemImage: "pencil")
                }
                .settingsGlassButtons()
                .disabled(!canEditLyrics)
                .fixedSize()
            } else {
                LyricsManagerTag(icon: "pencil", text: L10n.t("编辑中"), tint: .secondary)
            }
        }
    }

    /// 控制行下面几句要紧的话:已校准的后果、正文读不回来、写入失败、刚保存时逐字时间按字数分配了几句。
    @ViewBuilder
    private func notices(_ summary: EnrichCacheStore.Summary) -> some View {
        // 低可信的说清为什么、给一个划掉它的出口;歌词不对就用右上角的「搜索候选歌词」换。
        if isLowConfidence(summary), editMode == .preview, !detailIncomplete {
            SettingsFlowRow(spacing: 12, centersRowItems: true) {
                Text(L10n.t("自动匹配只得 1 分，歌词可能不属于这首歌"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Button {
                    Task { await setConfirmed(summary.key) }
                } label: {
                    Label(L10n.t("歌词正确"), systemImage: "checkmark")
                }
                .settingsGlassButtons()
                .fixedSize()
                .disabled(settingConfirmed || rematchRunningKey != nil)
                .help(L10n.t("从「低可信」中移走，歌词不变；歌词以后换了会重新判断"))
            }
            .padding(.top, 10)
        }
        // 校准过之后行为会变,就在动手的地方说清楚 —— 别让用户事后去猜。
        if pins.isPinned(summary.key) {
            Text(L10n.t("已校准的歌曲不再自动更换歌词源，以免歌词变化后校准失效。将偏移设回 0 即可解除"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 8)
        }
        if detailIncomplete {
            Label(L10n.t("无法读取这首歌曲的歌词内容（歌词文件缺失或损坏）。为避免覆盖磁盘上的内容，暂时无法保存修改。可通过「搜索候选歌词」重新采用"),
                  systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
        }
        if let error = store.lastError {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .font(.caption)
                .padding(.top, 8)
        }
        if let saveEditNote {
            Text(saveEditNote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 8)
        }
        if let note = writeback.note {
            HStack(spacing: 10) {
                Label(String(format: L10n.t("已写入 %@"), (note.path as NSString).lastPathComponent),
                      systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Button(L10n.t("在访达中显示")) { writeback.revealNoteFile() }
                    .buttonStyle(.link)
            }
            .font(.caption)
            .padding(.top, 8)
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private func lyricsArea(_ summary: EnrichCacheStore.Summary) -> some View {
        switch editMode {
        case .preview:
            let nowPlayingThis = summary.key == nowPlayingKey
            LyricsManagerPreviewList(
                rows: shownRows(summary),
                mode: effectiveDisplayMode(summary),
                isNowPlaying: nowPlayingThis,
                follow: $followPlayback,
                canSeek: nowPlayingThis && PlaybackCoordinator.shared.acceptsSeek,
                onSeek: { seek(toLyricsMs: $0) },
                resetKey: summary.key)
        case .lines:
            lineEditor(summary)
        case .text:
            textEditors(summary)
        }
    }

    /// 这首有没有这一档:译文看有没有译文,读音看缓存里有没有、或者歌词里有没有设置里开着读音的那几种字。
    private func isDisplayModeAvailable(_ mode: LyricsManagerDisplayMode, _ summary: EnrichCacheStore.Summary) -> Bool {
        switch mode {
        case .original: return true
        case .translation: return summary.hasTranslation
        case .romanization: return romanizationAvailable
        }
    }

    private func unavailableModeHelp(_ mode: LyricsManagerDisplayMode, _ summary: EnrichCacheStore.Summary) -> String {
        switch mode {
        case .original: return ""
        case .translation:
            let features = FeatureSettingsStore.shared
            let target = features.lyricsTranslationLanguage == .auto ? features.systemLanguage : features.lyricsTranslationLanguage.rawValue
            if TranslationEngineList.dialectWaitsForLLM(songLanguage: summary.songLanguage, target: target,
                                                        llmOn: features.isTranslationEngineOn(.llm)) {
                return L10n.t("闽南语歌词需用大模型翻译")
            }
            return L10n.t("这首歌曲无译文")
        case .romanization:
            if romanizationOffInSettings { return L10n.t("这首歌曲的语言未在设置的「标注读音的语言」中开启") }
            return L10n.t("这首歌曲无读音")
        }
    }

    /// 选的那一档这首没有时按「原文」显示,选择本身不改,换到有的歌又回来。
    private func effectiveDisplayMode(_ summary: EnrichCacheStore.Summary) -> LyricsManagerDisplayMode {
        isDisplayModeAvailable(displayMode, summary) ? displayMode : .original
    }

    /// 还没为这首算好行时给空:没经 preloadDetail 换过来的(onAppear、别处改选中),页面先按新歌画一轮、loadDetail 才跑,
    /// 这时手里的还是上一首的行,别把上一首的歌词显示成这一首(见 11 章决策 96)。
    private func shownRows(_ summary: EnrichCacheStore.Summary) -> [LyricsPreviewRow] {
        guard previewInputs.first == summary.key else { return [] }
        return effectiveDisplayMode(summary) == .romanization ? romanizedRows : previewRows
    }

    /// 预览的两份行都走播放引擎(LyricsPreviewText.rows),跟歌词窗口显示的同一批:有逐字歌词就是逐字那份的行和行首时间,跟
    /// 逐句编辑里写的一致。带读音那份用缓存里存的读音,加上按设置里
    /// 开着的文字种类现算的;「原文 + 读音」能不能点就看它有没有一句读音。输入没变就不重算:列表每重读一次都会走到这里。
    private func refreshPreviewRows(key: String, summary: EnrichCacheStore.Summary, lyrics: String, yrc: String, tr: String,
                                    roma: String, scripts pushed: RomanizationScripts? = nil,
                                    reading pushedReading: JapaneseReadingStyle? = nil) {
        let scripts = pushed ?? LocalPlaybackSource.shared.romanizationScripts
        let reading = pushedReading ?? LocalPlaybackSource.shared.japaneseReading
        let kana = store.kanaDonor(for: key)
        let kanaUser = store.kanaUser(for: key)
        let romaUser = store.romaUser(for: key)
        let language = summary.songLanguage
        let inputs = [key, lyrics, yrc, tr, roma, String(scripts.rawValue), reading.rawValue, kana, kanaUser, romaUser,
                      "\(language)"]
        guard inputs != previewInputs else { return }
        previewInputs = inputs
        previewRows = LyricsPreviewText.rows(lyrics: lyrics, yrc: yrc, translation: tr, title: summary.title, artist: summary.artist)
        let mayRomanize = summary.hasRomanization
            || LyricsPreviewText.mayHaveRomanization(lyrics, scripts: scripts, songLanguage: language)
        romanizedRows = mayRomanize
            ? LyricsPreviewText.rows(lyrics: lyrics, yrc: yrc, translation: tr, romanization: roma, romanizationScripts: scripts,
                                     kanaDonor: kana, kanaUser: kanaUser, romaUser: romaUser,
                                     japaneseReading: reading, songLanguage: language,
                                     title: summary.title, artist: summary.artist)
            : []
        romanizationAvailable = romanizedRows.contains { !($0.romanization ?? "").isEmpty }
        romanizationOffInSettings = !romanizationAvailable && (summary.hasRomanization
            || LyricsPreviewText.mayHaveRomanization(lyrics, scripts: .default, songLanguage: language))
    }

    /// 从这一句开始播放。
    private func seek(toLyricsMs ms: Int) {
        PlaybackCoordinator.shared.seek(toLyricsMs: ms)
    }

    // MARK: - 编辑

    /// 有词、不是纯音乐、正文读得回来、还没在编辑时才能进编辑。
    private var canEditLyrics: Bool {
        guard editMode == .preview, !detailIncomplete, let key = singleSelectedKey, key == editingKey,
              let summary = store.summary(forKey: key) else { return false }
        return summary.hasLyrics && !summary.isInstrumental
    }

    /// 预览状态下正文跟完整原文对不上(没写回):记下是哪一格、拆分时的底稿跟盘上对不对得上。
    private func logPreviewBufferWrite(_ field: String, key: String, edit: LyricsBodyEdit, body: String) {
        let loaded: String
        switch field {
        case "word": loaded = loadedWordText
        case "tr": loaded = loadedTr
        case "roma": loaded = loadedRoma
        default: loaded = loadedLyrics
        }
        editLog.notice("""
            body differs from split in preview, not written back: field=\(field, privacy: .public) key=\(key, privacy: .public) editingKey=\(editingKey ?? "nil", privacy: .public) \
            bodyMatchesSplit=\(body == edit.body, privacy: .public) splitMatchesDisk=\(edit.original == loaded, privacy: .public) \
            bodyLen=\(body.count, privacy: .public) splitLen=\(edit.body.count, privacy: .public)
            """)
    }

    private func captureEditBase() {
        guard let key = editingKey else { return }
        let main = loadedYRC.isEmpty ? editedLyricsBody : editedWordBody
        editedKanaBody = editsJapaneseReading ? kanaMarkupBody(main: main, key: key) : ""
        editBase = EditBase(key: key, main: main, tr: editedTrBody, roma: editedRomaBody, kana: editedKanaBody)
    }

    /// 这首是日文歌:编辑读音时能改振假名。
    private var editsJapaneseReading: Bool {
        Romanizer.looksJapaneseSong(loadedYRC.isEmpty ? loadedLyrics : loadedWordText)
    }

    /// 编辑振假名时那一列的底稿:有汉字的句子按现在显示的读音写成标注文本(用户改过的、歌词源自带的、借来的标注,
    /// 没标的用分词器的读音),别的句子留空。
    private func kanaMarkupBody(main: String, key: String) -> String {
        let annotation = KanaAnnotation.parse(lrc: loadedLyrics, donor: store.kanaDonor(for: key), user: store.kanaUser(for: key))
        let lines = LyricsEditableLines(body: main).lines.map { line in
            LyricsEditableLines.Line(stamps: line.stamps, text: UserReading.furiganaDraft(line.text, annotation: annotation))
        }
        return LyricsEditableLines(lines: lines).joined
    }

    /// 这一列现在编辑的是振假名(日文歌、显示读音时选了「假名」,或者缓存里没存罗马音)。
    private func editsKanaColumn(_ mode: LyricsManagerDisplayMode) -> Bool {
        mode == .romanization && editsJapaneseReading && (readingColumn == .kana || editedRoma.isEmpty)
    }

    /// 「编辑歌词」/ ⌘E:逐句格子。
    private func beginLineEditing() {
        guard canEditLyrics else { return }
        discardStalePreviewBuffer()
        captureEditBase()
        editMode = .lines
    }

    /// 「⋯ → 以文本方式编辑」:整段改(粘贴替换整份、加句、删句时用),跟逐句格子改的是同一份。
    private func beginTextEditing() {
        guard canEditLyrics || editMode == .lines else { return }
        discardStalePreviewBuffer()
        if editBase == nil { captureEditBase() }
        editMode = .text
    }

    /// Esc / 「放弃修改」:改过就先问一句,没改过直接退出编辑。
    private func requestDiscardEdits() {
        if isEditorDirty {
            showDiscardEditConfirm = true
        } else {
            endEditing()
        }
    }

    private func discardEdits() {
        store.dismissEditError()
        if let key = editingKey { loadDetail(key: key) }
        endEditing()
    }

    private func endEditing() {
        editMode = .preview
        editBase = nil
        focusedLine = nil
    }

    /// 正在编辑的那首已经不在缓存里(删掉、清空):编辑状态连同缓冲一起收掉,别留一份没有主人的「未保存的修改」,
    /// 等点别的歌时弹一个歌名为空、保存也存不进去的提示。
    private func dropEditorIfEntryGone() {
        guard let key = editingKey, store.summary(forKey: key) == nil else { return }
        endEditing()
        editingKey = nil
        editedLyrics = loadedLyrics
        editedTr = loadedTr
        editedRoma = loadedRoma
        editedWordText = loadedWordText
    }

    @ViewBuilder
    private func lineEditor(_ summary: EnrichCacheStore.Summary) -> some View {
        let wordTimed = !loadedYRC.isEmpty
        let mainBody = wordTimed ? editedWordBody : editedLyricsBody
        let mode = effectiveDisplayMode(summary)
        let kanaColumn = editsKanaColumn(mode)
        // 读音只编辑缓存里存着的那份;现算出来的读音不在条目里,改不了。日文歌改振假名不受这条限制。
        let secondaryBody: String? = mode == .translation ? editedTrBody
            : (kanaColumn ? editedKanaBody : (mode == .romanization && !editedRoma.isEmpty ? editedRomaBody : nil))
        let secondaryBaseBody: String? = mode == .translation ? editBase?.tr
            : (kanaColumn ? editBase?.kana : (mode == .romanization ? editBase?.roma : nil))
        VStack(alignment: .leading, spacing: 0) {
            editorBar(hint: wordTimed ? L10n.t("逐字歌词仅修改文字，每个字保留原有时间；新增或修改了时间戳的句子按字数分配时间")
                                      : L10n.t("点按时间可修改此句的时间戳"),
                      icon: wordTimed ? "lock.fill" : "info.circle",
                      switchTitle: L10n.t("以文本方式编辑"), onSwitch: beginTextEditing)
                .padding(.top, 12)
            if mode == .romanization, editsJapaneseReading {
                readingColumnBar(kanaColumn: kanaColumn)
                    .padding(.top, 8)
            }
            LyricsManagerLineEditor(
                main: LyricsEditableLines(body: mainBody),
                mainBase: LyricsEditableLines(body: editBase?.main ?? mainBody),
                secondary: secondaryBody.map { LyricsEditableLines(body: $0) },
                secondaryBase: secondaryBaseBody.map { LyricsEditableLines(body: $0) },
                timeLocked: wordTimed,
                onMainText: { index, text in setMainLine(index, text: text, wordTimed: wordTimed) },
                onMainStamps: { index, stamps in setMainLine(index, stamps: stamps, wordTimed: wordTimed) },
                onSecondaryText: { index, text in
                    if kanaColumn {
                        editedKanaBody = LyricsEditableLines(body: editedKanaBody).replacing(index, text: text).joined
                    } else {
                        setSecondaryLine(index, text: text, mode: mode)
                    }
                },
                onRevert: { index in revertLine(index, wordTimed: wordTimed) },
                focus: $focusedLine,
                isNowPlaying: summary.key == nowPlayingKey)
        }
    }

    private func setMainLine(_ index: Int, text: String? = nil, stamps: String? = nil, wordTimed: Bool) {
        if wordTimed {
            editedWordBody = LyricsEditableLines(body: editedWordBody).replacing(index, stamps: stamps, text: text).joined
            return
        }
        let current = LyricsEditableLines(body: editedLyricsBody)
        let updated = current.replacing(index, stamps: stamps, text: text)
        editedLyricsBody = updated.joined
        // 改时间戳:挂在这一句下面的译文、读音跟着挪,不然这一句就没了译文(11 章决策 197)。
        guard stamps != nil else { return }
        editedTrBody = Self.following(editedTrBody, from: current, to: updated)
        editedRomaBody = Self.following(editedRomaBody, from: current, to: updated)
        if !editedKanaBody.isEmpty { editedKanaBody = Self.following(editedKanaBody, from: current, to: updated) }
    }

    /// 编辑日文歌的读音时:那一列编辑罗马字还是振假名,选振假名时说一句写法。缓存里没存罗马音时只能改振假名。
    private func readingColumnBar(kanaColumn: Bool) -> some View {
        HStack(spacing: 12) {
            SettingsGlassTabPicker(selection: Binding(get: { kanaColumn ? .kana : .romaji }, set: { readingColumn = $0 }),
                                   options: LyricsManagerReadingColumn.allCases, label: \.title, compact: true,
                                   isDisabled: { $0 == .romaji && editedRoma.isEmpty })
                .fixedSize()
            if kanaColumn {
                Text(L10n.t("读音写在《》里，如 明日《あした》；要从别的字起标时在开头加 ｜"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    /// 译文 / 读音那一份跟着正文的时间戳挪(`LyricsEditableLines.restamped`);没挪动任何一行时原样返回,不改编辑缓冲。
    private static func following(_ body: String, from oldMain: LyricsEditableLines, to newMain: LyricsEditableLines) -> String {
        let lines = LyricsEditableLines(body: body)
        let moved = lines.restamped(from: oldMain, to: newMain)
        return moved == lines ? body : moved.joined
    }

    /// 存盘时交的译文、读音:整段文本里改了正文时间戳的,还停在原时间戳上的译文 / 读音行跟着挪;逐句格子改时间戳时
    /// setMainLine 已经当场挪过,这里挪不到东西。逐字歌词的时间轴不在这份正文里,不挪。
    private func secondaryFollowingMain() -> (tr: String, roma: String) {
        guard loadedYRC.isEmpty, let base = editBase, base.key == editingKey, base.main != editedLyricsBody else {
            return (editedTr, editedRoma)
        }
        let oldMain = LyricsEditableLines(body: base.main), newMain = LyricsEditableLines(body: editedLyricsBody)
        func follow(_ body: String, _ edit: LyricsBodyEdit, _ full: String) -> String {
            let moved = Self.following(body, from: oldMain, to: newMain)
            return moved == body ? full : edit.reassembled(body: moved)
        }
        return (follow(editedTrBody, trBodyEdit, editedTr), follow(editedRomaBody, romaBodyEdit, editedRoma))
    }

    private func setSecondaryLine(_ index: Int, text: String, mode: LyricsManagerDisplayMode) {
        switch mode {
        case .translation:
            editedTrBody = LyricsEditableLines(body: editedTrBody).replacing(index, text: text).joined
        case .romanization:
            editedRomaBody = LyricsEditableLines(body: editedRomaBody).replacing(index, text: text).joined
        case .original:
            break
        }
    }

    /// 「还原」:这一句的正文,和挂在它下面的译文、读音,改回打开编辑时的样子;打开编辑之后新加的那一句直接去掉。
    /// 按 `LyricsEditableLines.alignment` 找打开时对应的那一句,别按下标找:整段文本里增删过行就对到别的句子上了。
    private func revertLine(_ index: Int, wordTimed: Bool) {
        guard let base = editBase else { return }
        let mainBase = LyricsEditableLines(body: base.main)
        let current = LyricsEditableLines(body: wordTimed ? editedWordBody : editedLyricsBody)
        guard current.lines.indices.contains(index) else { return }
        guard let baseIndex = current.alignment(to: mainBase)[index] else {
            let removed = current.removing(index).joined
            if wordTimed { editedWordBody = removed } else { editedLyricsBody = removed }
            return
        }
        let original = mainBase.lines[baseIndex]
        let revertedMain = current.replacing(index, stamps: original.stamps, text: original.text)
        let reverted = revertedMain.joined
        if wordTimed { editedWordBody = reverted } else { editedLyricsBody = reverted }
        editedTrBody = Self.revertSecondary(editedTrBody, base: base.tr, mains: [current, revertedMain], index: index,
                                            baseMain: mainBase, baseIndex: baseIndex)
        editedRomaBody = Self.revertSecondary(editedRomaBody, base: base.roma, mains: [current, revertedMain], index: index,
                                              baseMain: mainBase, baseIndex: baseIndex)
        if !editedKanaBody.isEmpty {
            editedKanaBody = Self.revertSecondary(editedKanaBody, base: base.kana, mains: [current, revertedMain], index: index,
                                                  baseMain: mainBase, baseIndex: baseIndex)
        }
    }

    /// 挂在这一句下面的译文 / 读音改回打开时那一行。两边各按 `pairing` 找挂在哪一行,跟逐句格子显示的是同一行。
    /// 当前这一行先按还原前的正文找(改时间戳时译文跟着挪过,挂在挪过的那句下面),找不到再按还原后的找。
    private static func revertSecondary(_ body: String, base: String, mains: [LyricsEditableLines], index: Int,
                                        baseMain: LyricsEditableLines, baseIndex: Int) -> String {
        let current = LyricsEditableLines(body: body)
        let original = LyricsEditableLines(body: base)
        guard let line = mains.lazy.compactMap({ current.pairing(to: $0)[index] }).first,
              let baseLine = original.pairing(to: baseMain)[baseIndex] else {
            return body
        }
        let restored = original.lines[baseLine]
        return current.replacing(line, stamps: restored.stamps, text: restored.text).joined
    }

    /// 编辑区顶上那一条:左边一句说明,右边切到另一种编辑方式。逐句格子和整段文本两边同一个样子(见 11 章决策 68)。
    private func editorBar(hint: String, icon: String, switchTitle: String, onSwitch: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Label(hint, systemImage: icon)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(switchTitle, action: onSwitch)
                .buttonStyle(.link)
                .font(.system(size: 12, weight: .medium))
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCardBackground(cornerRadius: 10)
    }

    /// 整段文本编辑:歌词(整行 LRC,或逐字拼出来的每一行)、译文、读音各一个框。
    private func textEditors(_ summary: EnrichCacheStore.Summary) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                editorBar(hint: loadedYRC.isEmpty ? L10n.t("整段编辑可粘贴替换、增删句子；每行开头是这一句的时间戳")
                                                  : L10n.t("逐字歌词仅修改文字，每个字保留原有时间；新增或修改了时间戳的句子按字数分配时间"),
                          icon: loadedYRC.isEmpty ? "info.circle" : "lock.fill",
                          switchTitle: L10n.t("回到逐句编辑"), onSwitch: { editMode = .lines })
                if loadedYRC.isEmpty {
                    editorSection(title: L10n.t("歌词（LRC）"), icon: "text.alignleft", text: $editedLyricsBody, minHeight: 260, monospaced: true, showCopyButton: true, credit: summary.lyricsCredit)
                } else {
                    editorSection(title: L10n.t("歌词（逐字）"), icon: "text.word.spacing", text: $editedWordBody, minHeight: 260, monospaced: true, showCopyButton: true, credit: summary.lyricsCredit)
                }
                editorSection(title: L10n.t("译文"), icon: "character.book.closed", text: $editedTrBody, minHeight: 90, monospaced: false)
                editorSection(title: L10n.t("读音"), icon: "textformat.abc", text: $editedRomaBody, minHeight: 90, monospaced: false, latinIcon: true)
                if editsJapaneseReading, !editedKanaBody.isEmpty {
                    editorSection(title: L10n.t("假名"), icon: "character.textbox", text: $editedKanaBody, minHeight: 90, monospaced: false)
                    Text(L10n.t("读音写在《》里，如 明日《あした》；要从别的字起标时在开头加 ｜"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 14)
            .padding(.bottom, 120)
        }
    }

    /// latinIcon:图标必须画成拉丁字母才说得通(「罗马音」),理由见 LatinIconLabel。
    private func editorSection(title: String, icon: String, text: Binding<String>, minHeight: CGFloat, monospaced: Bool, latinIcon: Bool = false, showCopyButton: Bool = false,
                               credit: LyricsCredit? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Group {
                    if latinIcon {
                        LatinIconLabel(title, systemImage: icon)
                    } else {
                        Label(title, systemImage: icon)
                    }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                if showCopyButton {
                    Spacer()
                    // 文案跟着「解析决策」弹窗那个"拷贝"按钮统一(LyricsDecisionSheet),
                    // 全 App 只有这一个词表达"复制到剪贴板",不再多出一个"复制"当同义词。
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(credit?.appended(to: text.wrappedValue) ?? text.wrappedValue, forType: .string)
                        withAnimation { showCopyLyricsFeedback = true }
                        Task {
                            try? await Task.sleep(for: .seconds(1))
                            withAnimation { showCopyLyricsFeedback = false }
                        }
                    } label: {
                        Label(showCopyLyricsFeedback ? L10n.t("已拷贝") : L10n.t("拷贝"),
                              systemImage: showCopyLyricsFeedback ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(.glassIcon())
                    .foregroundStyle(.secondary)
                    .font(.caption)
                    .disabled(text.wrappedValue.isEmpty)
                }
            }
            TextEditor(text: text)
                .font(monospaced ? .system(.body, design: .monospaced) : .system(.body))
                .frame(minHeight: minHeight)
                .padding(8)
                .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
        }
    }
    /// 保存条左边写多少:一行放不下就少写一样,按钮上的字始终写全。
    private enum SaveBarText: CaseIterable {
        case fullHint, shortHint, titleOnly, none
    }

    /// 底部浮着的保存条:改了几处、快捷键,「放弃修改」(没改过时是「完成」)和「保存修改」。
    private func saveBar(key: String, summary: EnrichCacheStore.Summary) -> some View {
        let changes = editChangeCount
        return ViewThatFits(in: .horizontal) {
            ForEach(SaveBarText.allCases, id: \.self) { saveBarRow(key: key, summary: summary, changes: changes, text: $0) }
        }
        .controlSize(.large)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .frame(maxWidth: 680)
        // 不用液态玻璃,也不留一点透明:滚到下面的歌词会透出来跟提示糊在一起。跟侧栏自动匹配进度卡同一套底(见 11 章决策 68)。
        .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.14), radius: 14, y: 4)
    }

    private func saveBarRow(key: String, summary: EnrichCacheStore.Summary, changes: Int, text: SaveBarText) -> some View {
        HStack(spacing: 12) {
            if text != .none {
                Image(systemName: "pencil.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(changes > 0 ? String(format: L10n.plural("已修改 %@ 处", count: changes), "\(changes)") : L10n.t("尚未修改"))
                        .font(.system(size: 13, weight: .semibold))
                    if text != .titleOnly {
                        // 整段文本里方向键是移动光标,不提示换句。
                        Text(editMode == .text || text == .shortHint ? L10n.t("⌘S 保存 · Esc 放弃") : L10n.t("⌘S 保存 · Esc 放弃 · ↑↓ 换句"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .fixedSize()
            }
            Spacer(minLength: 0)
            Button(isEditorDirty ? L10n.t("放弃修改") : L10n.t("完成")) { requestDiscardEdits() }
                .keyboardShortcut(.cancelAction)
                .settingsGlassButtons()
                .buttonBorderShape(.capsule)
                .fixedSize()
            Button {
                Task {
                    guard await saveEdits(key: key, summary: summary) else { return }
                    endEditing()
                }
            } label: {
                Label(showSaveEditFeedback ? L10n.t("已保存") : L10n.t("保存修改"),
                      systemImage: showSaveEditFeedback ? "checkmark" : "square.and.arrow.down")
            }
            .keyboardShortcut("s", modifiers: .command)
            .settingsProminentGlassButton(tint: .accentColor)
            .fixedSize()
            .disabled(detailIncomplete || !isEditorDirty || isSavingEdits)
        }
    }

    /// 改了几处:正文、译文、读音里改过、新加、删掉的句数加起来(按行对齐算,见 LyricsEditableLines.changeCount)。
    private var editChangeCount: Int {
        guard let base = editBase else { return 0 }
        let main = LyricsEditableLines(body: loadedYRC.isEmpty ? editedLyricsBody : editedWordBody)
            .changeCount(from: LyricsEditableLines(body: base.main))
        let tr = LyricsEditableLines(body: editedTrBody).changeCount(from: LyricsEditableLines(body: base.tr))
        let roma = LyricsEditableLines(body: editedRomaBody).changeCount(from: LyricsEditableLines(body: base.roma))
        let kana = LyricsEditableLines(body: editedKanaBody).textChangedIndices(from: LyricsEditableLines(body: base.kana)).count
        return main + tr + roma + kana
    }

    /// 「保存修改」。存好了返回 true(调用方据此退出编辑);没存上编辑缓冲原样留着,红字横幅已经在说。
    private func saveEdits(key: String, summary: EnrichCacheStore.Summary) async -> Bool {
        // 用户没动的那几格交**盘上此刻**的值,不交编辑缓冲里的:编辑缓冲是打开这一页时载入的,这期间
        // 引擎可能补了机翻、重新打分换了更好的词;三格原样交回去会把那些新内容盖掉(连同译文记录)。
        // 列表快照闲时最多旧一轮轮询,先按盘上现状重读;用户改过的那几格盘上也变了就不存(LyricsEditConflict)。
        guard !isSavingEdits else { return false }
        isSavingEdits = true
        defer { isSavingEdits = false }
        await store.reloadIfStale()
        let disk = store.detail(for: key)
        guard disk.complete, editingKey == key else { return false }
        var followed = secondaryFollowingMain()
        // 改过的振假名:写法不对就不存;改过的句子按新读音重算罗马音(那一句的罗马音这次没手改时)。
        var kanaUser: String?
        if let base = editBase, editedKanaBody != base.kana {
            let mainNow = LyricsEditableLines(body: loadedYRC.isEmpty ? editedLyricsBody : editedWordBody)
            switch LyricsKanaEdit.resolve(
                kana: LyricsEditableLines(body: editedKanaBody).restamped(from: LyricsEditableLines(body: base.main), to: mainNow), kanaBase: LyricsEditableLines(body: base.kana), main: mainNow,
                storedUser: store.kanaUser(for: key),
                roma: romaBodyEdit.reassembled(body: editedRomaBody) == followed.roma ? editedRomaBody : nil,
                romaBase: base.roma, lrc: loadedLyrics, donor: store.kanaDonor(for: key))
            {
            case .invalid(let line):
                store.reportEditRejected(String(format: L10n.t("第 %@ 句的振假名写法不对，未保存：读音只写假名，《》外的文字要跟歌词一致"), "\(line)"))
                return false
            case .resolved(let user, let romaBody):
                kanaUser = user
                if let romaBody { followed.roma = romaBodyEdit.reassembled(body: romaBody) }
            }
        }
        let edits = LyricsEditConflict.Edits(main: editedLyrics != loadedLyrics || editedWordText != loadedWordText,
                                             tr: followed.tr != loadedTr, roma: followed.roma != loadedRoma)
        // 正文改成了空的、或者原来有时间轴改完一行时间戳都没有:整份换掉就丢了歌词或时间轴,还会置成人工修正,
        // 同外部编辑器那条(LyricsExternalEdit.decide)不存。
        if edits.main {
            let edited = loadedYRC.isEmpty ? editedLyrics : editedWordText
            let original = loadedYRC.isEmpty ? loadedLyrics : loadedWordText
            if !LyricsExternalEdit.hasLyricText(edited), LyricsExternalEdit.hasLyricText(original) {
                store.reportEditRejected(L10n.t("修改后没有歌词了，未保存；修改内容仍保留在编辑框中"))
                return false
            }
            if !LyricsExternalEdit.hasTimedLines(edited),
               !loadedYRC.isEmpty || LyricsExternalEdit.hasTimedLines(loadedLyrics) {
                store.reportEditRejected(L10n.t("修改后的歌词不含任何时间戳，未保存（否则会丢失原有时间轴）；修改内容仍保留在编辑框中"))
                return false
            }
        }
        guard !LyricsEditConflict.conflicts(
            loaded: LyricsEditConflict.Cells(lyrics: loadedLyrics, yrc: loadedYRC, tr: loadedTr, roma: loadedRoma),
            disk: LyricsEditConflict.Cells(lyrics: disk.lyrics, yrc: disk.yrc, tr: disk.tr, roma: disk.roma),
            edits: edits) else {
            store.reportEditConflict()
            return false
        }
        var lyrics = editedLyrics != loadedLyrics ? editedLyrics : disk.lyrics
        let tr = edits.tr ? followed.tr : disk.tr
        let roma = edits.roma ? followed.roma : disk.roma
        // 逐字歌词改了字:以载入时那份逐字为底套回去,整行歌词里对得上的行跟着换(LyricsWordTimingEdit)。
        var yrc: String?
        var word: LyricsWordTimingEdit.Result?
        if !loadedYRC.isEmpty, editedWordText != loadedWordText {
            let result = LyricsWordTimingEdit.apply(edited: editedWordText, yrc: loadedYRC, lrc: lyrics)
            yrc = result.yrc
            lyrics = result.lrc
            word = result
        }
        let before = (lyrics: offsetContent.lyrics, yrc: offsetContent.lyricsYRC)
        // 没存上就到此为止:红字横幅已经在说,编辑缓冲里用户敲的内容原样留着,别闪「已保存」。
        // undoable:引擎留下这首改之前的完整状态,详情页那一行给「撤销」(见 11 章决策 178)。
        // 手改译文不换语言:引擎见译文变了会清掉语言标记,这里把盘上那份的语言交回去,换目标语言时才认得出它是旧语言的
        // (10 章决策 92)。原来没有译文的、语言不详的不交。
        let trLang = edits.tr && !disk.tr.isEmpty ? store.translationLanguage(for: key) : ""
        let saved = await store.saveEdit(key: key, lyrics: lyrics, tr: tr, roma: roma, yrc: yrc,
                                         trLang: trLang.isEmpty ? nil : trLang, kanaUser: kanaUser, undoable: true)
        guard saved.ok else { return false }
        // 存的过程中切到了别的歌:编辑缓冲和偏移已经是那一首的了,别用这首的结果去改。
        guard editingKey == key else { return true }
        // 只改了字、时间轴没动:单曲偏移按正文指纹存,搬到新正文下,不然调好的偏移看着像没了。
        let after = store.detail(for: key)
        var carried: (from: String, to: String)?
        if word?.timingUnchanged ?? (yrc == nil && LyricsWordTimingEdit.sameLineTimes(before.lyrics, after.lyrics)) {
            carried = ownOffsetCarry(summary, from: before, to: (after.lyrics, after.yrc))
            carryOffset(summary, from: before, to: (after.lyrics, after.yrc))
        }
        // 编辑缓冲换成刚落盘的权威内容(不再算未保存);歌词内容可能改了,offset 的 key(内容指纹)也跟着
        // 变,loadDetail 顺带按盘上那份重算偏移状态。
        loadDetail(key: key)
        if let estimated = word?.estimatedLines, estimated > 0 {
            let note = String(format: L10n.t("%@ 句为新增或修改了时间戳，已按字数分配逐字时间"), "\(estimated)")
            saveEditNote = note
            Task {
                try? await Task.sleep(for: .seconds(5))
                if saveEditNote == note { withAnimation { saveEditNote = nil } }
            }
        }
        flashSaveEditFeedback()
        if let id = saved.undoID {
            showDetailEcho(key: key, text: L10n.t("已保存"), undoID: id, carried: carried)
        }
        return true
    }

    /// 这首自己有单曲偏移(不是读穿同曲别的写法的)时,保存会把它从旧正文的偏移键搬到新正文下:返回这两个键,撤销时搬回去。
    /// 读穿来的不用搬回:放回旧正文之后照样读穿那一份。
    private func ownOffsetCarry(_ summary: EnrichCacheStore.Summary, from old: (lyrics: String, yrc: String),
                                to new: (lyrics: String, yrc: String)) -> (from: String, to: String)? {
        let oldKey = LyricsOffsetStore.trackKey(artist: summary.artist, title: summary.title, lyrics: old.lyrics, lyricsYRC: old.yrc)
        let newKey = LyricsOffsetStore.trackKey(artist: summary.artist, title: summary.title, lyrics: new.lyrics, lyricsYRC: new.yrc)
        guard oldKey != newKey, LyricsOffsetStore.shared.offset(forKey: oldKey) != 0 else { return nil }
        return (oldKey, newKey)
    }

    /// 标 / 撤纯音乐(详情页按钮、「⋯」、列表右键):带 undoable 写回,引擎给了 undo_id 就在详情页那一行说一句、带「撤销」。
    /// 右键的不是详情页正显示的那首时,回声挂在那首上,这一页看不到、到时收掉。
    private func setInstrumental(_ key: String, _ value: Bool) async {
        let result = await store.setInstrumental(key: key, value, undoable: true)
        guard result.ok, let id = result.undoID else { return }
        showDetailEcho(key: key, text: value ? L10n.t("已标为纯音乐") : L10n.t("已取消纯音乐标记"), undoID: id)
    }

    /// 「歌词正确」:引擎只记下认可了现在这一份,这首从「低可信」里移走(正看着「低可信」时列表里也没了,详情留着),
    /// 详情页那一行说一句、带「撤销」。看着的这份刚好被引擎换掉了就不记,请用户看新的那份。
    private func setConfirmed(_ key: String) async {
        guard !settingConfirmed, editingKey == key else { return }
        settingConfirmed = true
        let result = await store.setConfirmed(key: key, true, lyrics: loadedLyrics)
        settingConfirmed = false
        if result.ok {
            showDetailEcho(key: key, text: L10n.t("已标记为歌词正确"), undoID: "confirm-" + UUID().uuidString, confirmed: true)
        } else if result.errorCode == LyricsConfirmation.changedCode {
            showDetailEcho(key: key, text: L10n.t("这首歌的歌词刚刚更换过，请重新核对"), ok: false)
        }
    }

    /// 详情页那一行说一句;给了 `undoID` 就带「撤销」、停 offerSeconds,不带的停 2.5 秒。重新匹配的结论、上一条回声和它的
    /// 「撤销」都收掉。
    private func showDetailEcho(key: String, text: String, ok: Bool = true, undoID: String? = nil,
                                carried: (from: String, to: String)? = nil, confirmed: Bool = false) {
        detailEchoGeneration += 1
        let generation = detailEchoGeneration
        rematchResult = nil
        detailUndo = undoID.map { DetailUndo(id: $0, key: key, carried: carried, confirmed: confirmed) }
        withAnimation { detailEcho = DetailEcho(key: key, text: text, ok: ok) }
        Task {
            try? await Task.sleep(for: .seconds(undoID != nil ? LyricsEditUndo.offerSeconds : 2.5))
            guard generation == detailEchoGeneration, !detailUndoing else { return }
            detailUndo = nil
            withAnimation { detailEcho = nil }
        }
    }

    /// 重新匹配的结论旁边给「撤销」:结论那一行照旧留着,「撤销」停 offerSeconds。
    private func offerRematchUndo(key: String, undoID: String) {
        detailEchoGeneration += 1
        let generation = detailEchoGeneration
        detailUndo = DetailUndo(id: undoID, key: key, carried: nil)
        Task {
            try? await Task.sleep(for: .seconds(LyricsEditUndo.offerSeconds))
            guard generation == detailEchoGeneration, !detailUndoing else { return }
            detailUndo = nil
        }
    }

    /// 收掉回声和「撤销」(换歌、关窗、别处又改了这首)。
    private func dropDetailEcho() {
        detailEchoGeneration += 1
        detailUndo = nil
        detailEcho = nil
    }

    @ViewBuilder
    private func detailUndoButton(key: String) -> some View {
        if let undo = detailUndo, undo.key == key, editMode == .preview {
            LyricsEditUndoButton(disabled: detailUndoing || rematchRunningKey != nil || isSavingEdits) {
                Task { await undoDetailEdit() }
            }
        }
    }

    /// 「撤销」:引擎核对这首在那一笔之后没被动过,原样放回(见 11 章决策 177、178)。保存时搬过的单曲偏移搬回去;成功后编辑框
    /// 换成放回去的内容、说「已撤销」,失败说一句原因。等待期间换了歌就不动这一页。
    private func undoDetailEdit() async {
        guard let pending = detailUndo, !detailUndoing else { return }
        detailUndoing = true
        let result = pending.confirmed ? await store.setConfirmed(key: pending.key, false, lyrics: "")
            : await store.undoEdit(undoID: pending.id)
        detailUndoing = false
        if result.ok, let carried = pending.carried {
            LyricsOffsetStore.shared.carryOffset(from: carried.to, to: carried.from, pinKey: pending.key,
                                                 siblings: EnrichCacheReader.offsetSiblings(forKey: pending.key))
        }
        guard detailUndo?.id == pending.id else { return }
        guard result.ok else {
            showDetailEcho(key: pending.key, text: LyricsEditUndo.failureText(result), ok: false)
            return
        }
        if editingKey == pending.key, !isEditorDirty { loadDetail(key: pending.key) }
        showDetailEcho(key: pending.key, text: L10n.t("已撤销"))
    }

    /// 时间轴偏移 − / +:按设置里的步长在当前值上加减,跟敲一个数回车走同一条写入路径。
    private func nudgeOffset(_ summary: EnrichCacheStore.Summary, direction: Int) {
        let current = LyricsOffsetStore.shared.offset(forKey: currentOffsetKey(summary), siblings: offsetSiblings)
        editedOffsetSeconds = AppSettings.formattedSeconds(ms: current + direction * AppSettings.shared.lyricsOffsetStepMs)
        applyOffsetEdit(summary)
    }

    // MARK: - 没有歌词时的几页

    /// 缺歌词:为什么没词、下一步做什么。三个出口:重新自动匹配(最常用)、搜索候选歌词、标为纯音乐。
    private func missingState(_ summary: EnrichCacheStore.Summary) -> some View {
        let reason = MissingReason(summary)
        return VStack(spacing: 14) {
            Image(systemName: reason.icon)
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(reason.title)
                .font(.system(size: 19, weight: .semibold))
            Text(reason.explanation(resolvedAt: summary.resolvedAt.map(Self.dayText)))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 470)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button {
                    Task { await runRematch(key: summary.key) }
                } label: {
                    Label(L10n.t("重新自动匹配"), systemImage: "wand.and.stars")
                }
                .settingsProminentGlassButton(tint: .accentColor)
                .disabled(rematchBlocked)
                Group {
                    Button {
                        openSearchWindow(summary)
                    } label: {
                        Label(L10n.t("搜索候选歌词"), systemImage: "magnifyingglass")
                    }
                    .disabled(rematchRunningKey != nil)
                    Button {
                        Task { await setInstrumental(summary.key, true) }
                    } label: {
                        Label(L10n.t("标为纯音乐"), systemImage: "pianokeys")
                    }
                }
                .settingsGlassButtons()
                .buttonBorderShape(.capsule)
            }
            .controlSize(.large)
            .padding(.top, 6)
            if summary.missReason == .noReply {
                noResponderBatchLine(summary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 56)
    }

    /// 没词的三种原因(纯音乐、只有纯文本的另有一页),跟列表行的标签一致;判不出原因的归「未找到歌词」。
    private enum MissingReason {
        case noResponder
        case indexed
        case none

        init(_ summary: EnrichCacheStore.Summary) {
            switch summary.missReason {
            case .noReply: self = .noResponder
            case .listed: self = .indexed
            case .notFound, nil: self = .none
            }
        }

        var icon: String {
            switch self {
            case .noResponder: return "antenna.radiowaves.left.and.right.slash"
            case .indexed: return "music.note"
            case .none: return "text.badge.xmark"
            }
        }

        var title: String {
            switch self {
            case .noResponder: return L10n.t("本轮无歌词源应答")
            case .indexed: return L10n.t("歌词源已收录这首歌曲，但暂无歌词")
            case .none: return L10n.t("未找到歌词")
            }
        }

        func explanation(resolvedAt day: String?) -> String {
            switch self {
            case .noResponder:
                if let day {
                    return String(format: L10n.t("%@解析时无任何歌词源应答，可能是当时网络不可用，并不代表这首歌曲无歌词。重新自动匹配通常可找到歌词"), day)
                }
                return L10n.t("上次解析时无任何歌词源应答，可能是当时网络不可用，并不代表这首歌曲无歌词。重新自动匹配通常可找到歌词")
            case .indexed:
                return L10n.t("网易云音乐或 QQ 音乐已收录这首歌曲，但尚未提供歌词，常见于新发行的歌曲。重新匹配效果有限，可搜索候选歌词或稍后重试")
            case .none:
                return L10n.t("已搜索的歌词源均未提供这首歌曲的歌词。可搜索候选歌词手动选择；若为纯音乐，可标为纯音乐")
            }
        }
    }

    /// 「无源应答」那一页底下一行:同样没有源应答的还有几首,一起自动匹配;已经在跑就说进度在哪。
    @ViewBuilder
    private func noResponderBatchLine(_ summary: EnrichCacheStore.Summary) -> some View {
        if fillSweepStatus?.running == true || fillSweepPending {
            Text(L10n.t("自动匹配正在进行，可在左下角查看进度"))
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            let keys = noResponderRetryableKeys
            let others = keys.filter { $0 != summary.key }.count
            if others > 0 {
                Button(String(format: L10n.plural("另有 %@ 首歌曲无源应答 · 全部自动匹配", count: others), "\(others)")) {
                    requestFillSweep(keys)
                }
                .buttonStyle(.link)
                .font(.caption)
            }
        }
    }

    /// 标了纯音乐:各处不显示歌词、不再自动搜;有词的话词还留着,取消标记就回来。
    private func instrumentalState(_ summary: EnrichCacheStore.Summary) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "waveform")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(L10n.t("已标为纯音乐"))
                .font(.system(size: 19, weight: .semibold))
            Text(summary.hasLyrics
                 ? L10n.t("各处显示为纯音乐，不自动搜索歌词。原有歌词将保留，取消标记即可恢复")
                 : L10n.t("各处显示为纯音乐，不自动搜索歌词"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 470)
            HStack(spacing: 10) {
                Button {
                    Task { await setInstrumental(summary.key, false) }
                } label: {
                    Label(L10n.t("取消标记"), systemImage: "pianokeys.inverse")
                }
                .help(L10n.t("取消「纯音乐」标记：已有歌词的恢复显示，无歌词的重新加入自动匹配队列"))
                Button {
                    openSearchWindow(summary)
                } label: {
                    Label(L10n.t("搜索候选歌词"), systemImage: "magnifyingglass")
                }
                .disabled(rematchRunningKey != nil)
            }
            .settingsGlassButtons()
            .controlSize(.large)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 56)
    }

    /// 只有纯文本兜底(没有时间轴):照常显示文本,顶上一句话加「搜索候选歌词」。
    private func plainTextState(_ summary: EnrichCacheStore.Summary) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Label(L10n.t("这首歌曲仅有纯文本歌词，无时间轴。可搜索带时间轴的歌词"), systemImage: "text.quote")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button {
                    openSearchWindow(summary)
                } label: {
                    Label(L10n.t("搜索候选歌词"), systemImage: "magnifyingglass")
                }
                .settingsGlassButtons()
                .disabled(rematchRunningKey != nil)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .settingsCardBackground(cornerRadius: 10)
            .padding(.top, 14)
            ScrollView {
                Text(plainLyricsText)
                    .font(.system(size: 15))
                    .lineSpacing(6)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 14)
                    .padding(.bottom, 40)
            }
        }
    }

    // MARK: - 「重新自动匹配」实现

    @ViewBuilder
    private func rematchStatusRow(key: String, summary: EnrichCacheStore.Summary) -> some View {
        if rematchRunningKey == key {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(rematchTotal > 0
                     ? String(format: L10n.t("正在重新匹配…（%1$@/%2$@）"), "\(rematchDone)", "\(rematchTotal)")
                     : L10n.t("正在重新匹配…"))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        } else if let echo = detailEcho, echo.key == key {
            HStack(spacing: 8) {
                Label(echo.text, systemImage: echo.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(echo.ok ? Color.secondary : Color.orange)
                detailUndoButton(key: key)
            }
        } else if let result = rematchResult, result.key == key {
            HStack(spacing: 8) {
                Label(result.text, systemImage: result.icon)
                    .font(.caption)
                    .foregroundStyle(result.tint)
                detailUndoButton(key: key)
            }
        }
    }

    /// 请引擎对这一首跑一轮「重新自动匹配」(见 LyricsRematch),等它的结论。
    private func runRematch(key: String) async {
        rematchGeneration += 1
        let generation = rematchGeneration
        rematchRunningKey = key
        rematchResult = nil
        dropDetailEcho()
        rematchDone = 0
        rematchTotal = 0
        let id = UUID().uuidString
        rematchRequestID = id
        guard let line = await LyricsRematchRunner.run(
            key: key, id: id, isCurrent: { generation == rematchGeneration },
            onProgress: { sourcesDone, sourcesTotal in
                rematchDone = sourcesDone
                rematchTotal = sourcesTotal
            }) else { return }
        // 「正在重新匹配」撑到列表重读完再清:中途清掉的话状态行会空一下、按钮也提前解禁。
        await store.reload(onlyIfChanged: true)
        guard generation == rematchGeneration else { return }
        finishRematch(key: key, line: line)
        // 这一轮改了歌词选择时引擎在结论里给 undo_id:结论旁边给「撤销」。
        if let undoID = LyricsRematch.undoID(of: LyricsRematch.current, id: id) { offerRematchUndo(key: key, undoID: undoID) }
    }

    /// 一轮重新匹配的收尾(详情页那颗按钮、搜索面板那颗共用):换了词就把编辑框换成盘上的新内容(编辑框此刻属于
    /// 别的歌就不碰),结论挂在详情页那一行。调用前列表要先重读过。
    private func finishRematch(key: String, line: LyricsRematch.Line) {
        // 编辑缓冲里有没保存的改动就不重载(右键菜单在编辑中已点不了,这里兜住别的入口),保存时按格合并,同 summariesGeneration 那条。
        if line.tone == .changed, editingKey == key, !isEditorDirty { loadDetail(key: key) }
        // 歌词同步开着时同一共享组跟着这一首换了词(18 章决策 33):结论后面接一句。
        var text = LyricsRematchRunner.text(line)
        let followers = LyricsRematch.followers(of: LyricsRematch.current, key: key)
        if followers > 0 {
            text += String(format: L10n.t("；另外 %d 个同曲条目也将使用此版本"), followers)
        }
        dropDetailEcho()
        rematchResult = RematchOutcome(key: key, tone: line.tone, text: text)
        rematchRunningKey = nil
    }


    private func loadDetail(key: String) {
        let d = store.detail(for: key)
        editingKey = key
        loadedLyrics = d.lyrics
        loadedTr = d.tr
        loadedRoma = d.roma
        detailIncomplete = !d.complete
        editedLyrics = d.lyrics
        editedTr = d.tr
        editedRoma = d.roma
        loadedYRC = LyricsWordTimingEdit.hasWordLines(d.yrc) ? d.yrc : ""
        loadedWordText = loadedYRC.isEmpty ? "" : LyricsWordTimingEdit.editableText(yrc: loadedYRC)
        editedWordText = loadedWordText
        saveEditNote = nil
        if let summary = store.summary(forKey: key) {
            resetBodyEdits(title: summary.title, artist: summary.artist, split: editMode != .preview)
            refreshOffsetState(key: key, artist: summary.artist, title: summary.title, lyrics: d.lyrics, yrc: d.yrc)
            refreshPreviewRows(key: key, summary: summary, lyrics: d.lyrics, yrc: loadedYRC, tr: d.tr, roma: d.roma)
            plainLyricsText = !summary.hasLyrics && summary.hasPlainTextFallback ? store.plainLyrics(for: key) : ""
        }
        manualConflictKeys = store.manualConflict(forKey: key)
        instrumentalFollowsGroup = followsGroupInReader(key: key)
        if manualConflictKeys.count < 2 {
            confirmManualConflict = false
        }
        // 编辑模式跟着「这一份缓冲是哪首」走:同一首重载了就按新内容重记逐句对比的底稿,换了别的歌就退出编辑,
        // 免得拿上一首的句子当底稿(改动计数、「改过」标记、「还原」全会错,还原再保存会把上一首的句子写进这首)。
        if editMode != .preview {
            if editBase?.key == key { captureEditBase() } else { endEditing() }
        }
    }

    /// 四个编辑框的正文按刚载入的完整原文当场拆好,跟 detailView 里那四对 onChange 拆的是同一份:那几条看到正文已经
    /// 对得上就直接返回、不再写状态,换歌时整页少算一轮。
    /// `split` 为 false(只看预览)时不摘署名行、正文先放原文,进编辑前由 discardStalePreviewBuffer 重拆。
    private func resetBodyEdits(title: String, artist: String, split: Bool) {
        func edit(_ lyrics: String) -> LyricsBodyEdit {
            split ? LyricsBodyEdit(lyrics: lyrics, title: title, artist: artist) : LyricsBodyEdit(unsplit: lyrics)
        }
        lyricsBodyEdit = edit(editedLyrics)
        editedLyricsBody = lyricsBodyEdit.body
        wordBodyEdit = edit(editedWordText)
        editedWordBody = wordBodyEdit.body
        trBodyEdit = edit(editedTr)
        editedTrBody = trBodyEdit.body
        romaBodyEdit = edit(editedRoma)
        editedRomaBody = romaBodyEdit.body
    }

    /// 别处改了单曲偏移(修订号变了):按存储里此刻的值刷新这一条的借用来源;这一条的值真变了才回填输入框,
    /// 别的歌落盘时不碰它,不然框里敲到一半、还没回车的数会被冲掉。
    private func refreshShownOffset() {
        guard let key = editingKey, let summary = store.summary(forKey: key) else { return }
        let offsetKey = currentOffsetKey(summary)
        offsetBorrowedFrom = LyricsOffsetStore.shared.borrowedOffsetSource(forKey: offsetKey, siblings: offsetSiblings)
            .map { borrowedOffsetDisplayName($0, ownKey: key) }
        let ms = LyricsOffsetStore.shared.offset(forKey: offsetKey, siblings: offsetSiblings)
        guard ms != shownStoredOffsetMs else { return }
        showStoredOffset(ms)
    }

    /// 同步开着、读取器里同一个共享组还有别的写法:标纯音乐会跟着同组一起标。
    private func followsGroupInReader(key: String) -> Bool {
        EnrichCacheReader.sharesEntityLyrics && store.songMembership(forKey: key).map { own in
            EnrichCacheReader.songShareMembers(of: own).contains { $0 != key }
        } == true
    }

    /// `loadDetail` 里取自读取器的那几样重取一次,变了才动;偏移输入框只在存储里的值变了时回填(同 `refreshShownOffset`)。
    private func refreshReaderDerivedDetail(key: String) {
        let follows = followsGroupInReader(key: key)
        if follows != instrumentalFollowsGroup { instrumentalFollowsGroup = follows }
        let siblings = EnrichCacheReader.offsetSiblings(forKey: key)
        guard siblings != offsetSiblings else { return }
        offsetSiblings = siblings
        refreshShownOffset()
    }

    /// 输入框回填成存储里的值,并记下来(`refreshShownOffset` 据它判断这一条有没有变)。
    private func showStoredOffset(_ ms: Int) {
        shownStoredOffsetMs = ms
        editedOffsetSeconds = AppSettings.formattedSeconds(ms: ms)
    }

    // 跟 loadDetail 共用——"保存修改"/采纳联网候选歌词之后也要重新调这个:磁盘上的
    // 歌词内容变了,LyricsOffsetStore 的 key(内容指纹的一部分)跟着变,输入框要显示
    // "新内容对应的偏移值"(通常是 0,内容变了旧的校正值自然对不上、查不到),而不是
    // 继续显示改之前那份内容的偏移值。
    private func refreshOffsetState(key: String, artist: String, title: String, lyrics: String, yrc: String) {
        let content = LyricsOffsetContent(artist: artist, title: title, lyrics: lyrics, lyricsYRC: yrc)
        offsetContent = content
        offsetSiblings = EnrichCacheReader.offsetSiblings(forKey: key)
        let offsetKey = content.key
        offsetBorrowedFrom = LyricsOffsetStore.shared.borrowedOffsetSource(forKey: offsetKey, siblings: offsetSiblings)
            .map { borrowedOffsetDisplayName($0, ownKey: key) }
        showStoredOffset(LyricsOffsetStore.shared.offset(forKey: offsetKey, siblings: offsetSiblings))
    }

    /// 只改了字的保存:这首的单曲偏移从旧正文的指纹搬到新正文下(新指纹下已经有值就不动;见 LyricsOffsetStore.carryOffset)。
    private func carryOffset(_ summary: EnrichCacheStore.Summary, from old: (lyrics: String, yrc: String),
                             to new: (lyrics: String, yrc: String)) {
        let oldKey = LyricsOffsetStore.trackKey(artist: summary.artist, title: summary.title, lyrics: old.lyrics, lyricsYRC: old.yrc)
        let newKey = LyricsOffsetStore.trackKey(artist: summary.artist, title: summary.title, lyrics: new.lyrics, lyricsYRC: new.yrc)
        LyricsOffsetStore.shared.carryOffset(from: oldKey, to: newKey, pinKey: summary.key, siblings: offsetSiblings)
    }

    /// 控制行每次重画都要它,所以用换正文时算好的那份,别在这里现算指纹(要把整份正文过一遍 SHA-256)。
    private func currentOffsetKey(_ summary: EnrichCacheStore.Summary) -> String {
        offsetContent.key(artist: summary.artist, title: summary.title)
    }

    private func applyOffsetEdit(_ summary: EnrichCacheStore.Summary) {
        // 解析不了、不是有限数或超出范围(见 LyricsOffsetInput)时不写入,输入框改回当前生效的值:别当成 0 秒,那会把手动
        // 校正过的偏移悄悄清掉;输入框弹回原来的数字,就看得出这次输入没被接受。
        guard let ms = LyricsOffsetInput.milliseconds(from: editedOffsetSeconds) else {
            showStoredOffset(LyricsOffsetStore.shared.offset(forKey: currentOffsetKey(summary), siblings: offsetSiblings))
            return
        }
        // pinKey 用 summary.key(缓存 key 本身,已归一化)—— 播放侧算的是
        // EnrichCacheKeys.normalizedKey,两边必须是同一个身份,否则在这里校准的歌跟播放时
        // 钉住的歌是两条记录(见 LocalPlaybackSource.currentPinKey 的注释)。
        LyricsOffsetStore.shared.setOffset(ms, forKey: currentOffsetKey(summary), pinKey: summary.key, siblings: offsetSiblings)
        // 回填存下之后的值:正文读不回来(指纹为空)时存储不写,框里弹回原值,看得出这次没生效。
        showStoredOffset(LyricsOffsetStore.shared.offset(forKey: currentOffsetKey(summary), siblings: offsetSiblings))
        offsetBorrowedFrom = nil
        PlaybackCoordinator.shared.refreshLyricsOffsetForCurrentTrack()
    }

    private func resetOffsetEdit(_ summary: EnrichCacheStore.Summary) {
        LyricsOffsetStore.shared.reset(forKey: currentOffsetKey(summary), pinKey: summary.key, siblings: offsetSiblings)
        showStoredOffset(0)
        offsetBorrowedFrom = nil
        PlaybackCoordinator.shared.refreshLyricsOffsetForCurrentTrack()
    }

    /// 一条写法给人看的名字:「歌名 — 歌手」,歌词管理里没有这条时按写法键的前两段。
    private func writingDisplayName(_ key: String) -> String {
        if let s = store.summary(forKey: key) {
            return s.shownArtist.isEmpty ? s.shownTitle : "\(s.shownTitle) — \(s.shownArtist)"
        }
        let parts = key.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        return parts.count > 1 ? "\(parts[1]) — \(parts[0])" : key
    }

    /// 偏移借来的那条(单曲偏移键前两段)给人看的名字:同一首歌里前两段对得上的第一条写法;找不到时照原样显示。
    private func borrowedOffsetDisplayName(_ name: String, ownKey: String) -> String {
        guard let song = store.songMembership(forKey: ownKey)?.song else { return name }
        let match = EnrichCacheReader.songWritings(of: song).first { LyricsOffsetSiblings.name(ofWritingKey: $0) == name }
        return match.map(writingDisplayName) ?? name
    }
}

// internal 而非 private——「解析决策」弹窗(LyricsDecisionSheet)复用同一个胶囊样式,
// 跟 sourceColor/sourceDisplayName 放开成 internal 是同一个理由。
struct InfoChip: View {
    let icon: String
    let text: String
    let tint: Color

    var body: some View {
        Label(text, systemImage: icon)
            .font(.caption.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(tint.opacity(0.12), in: Capsule())
    }
}

/// 「解析决策」两槽都读不出来时的那一页。
private struct DecisionUnavailableSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            ContentUnavailableView(L10n.t("无法读取这首歌曲的解析记录"), systemImage: "list.number")
            HStack {
                Spacer()
                Button(L10n.t("完成")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .settingsGlassButtons(inSheet: true)
            }
        }
        .padding(20)
        .frame(width: 360, height: 220)
    }
}

/// 「写入歌曲文件」挂在歌词管理「⋯」按钮上的修饰:按正在放的文件重查、确认框、失败框、调试深链。
private struct LyricsWritebackHooks: ViewModifier {
    @ObservedObject var controller: LyricsWritebackController
    let probePath: String?
    let begin: () -> Void

    func body(content: Content) -> some View {
        content
            .task(id: probePath) { await controller.refreshProbe(path: probePath) }
            .alert(L10n.t("将歌词写入歌曲文件？"), isPresented: Binding(
                get: { controller.plan != nil }, set: { if !$0 { controller.cancel() } }),
                   presenting: controller.plan) { plan in
                Button(plan.hasLyrics ? L10n.t("替换") : L10n.t("写入")) { Task { await controller.confirm(plan) } }
                Button(L10n.t("取消"), role: .cancel) { controller.cancel() }
            } message: { plan in
                Text(LyricsWritebackController.confirmMessage(plan))
            }
            .alert(L10n.t("没能写入歌曲文件"), isPresented: Binding(
                get: { controller.failure != nil }, set: { if !$0 { controller.failure = nil } })) {
                Button(L10n.t("好"), role: .cancel) { controller.failure = nil }
            } message: {
                Text(controller.failure ?? "")
            }
            .onReceive(NotificationCenter.default.publisher(for: DebugDeepLinks.lyricsWritebackNotification)) { note in
                switch note.object as? String {
                case "open": begin()
                case "confirm": Task { await controller.confirm() }
                case "cancel": controller.cancel()
                default: break
                }
            }
    }
}
