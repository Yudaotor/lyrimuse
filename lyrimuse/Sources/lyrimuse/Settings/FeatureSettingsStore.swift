import Foundation
import LyrimuseCore
import os
import SwiftUI

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "feature-settings")

// 十八个歌词源——rawValue 必须跟 lyrimuse-engine/features.go 的 lyricSourceXxx 常量逐字对应,
// 这是两侧通过共享 json 文件交换的字符串。displayName/color 直接委托给
// LyricsManagerView.swift 已有的 sourceDisplayName/sourceColor(那两个函数也在给
// "歌词管理"窗口的来源筛选/列表用),不重复维护第二份名字/颜色映射。
//
// **声明顺序是有语义的,不是随手排的**,它同时是两处的顺序:
//   ① 设置页「歌词来源」那张卡里勾选框的展示序(`ForEach(LyricsSource.allCases)`);
//   ② 「顺序优先」模式下 `lyricsPriorityOrder` 的**默认值**(`LyricsPriorityEntry.defaultOrder`)——
//      也就是新装机器上"按顺序取第一个有结果的源"真正的取用顺序。用户拖拽排过之后
//      以自己那份为准,改这里只影响没排过的人。
// 所以它必须跟引擎各歌词源描述符的 `DefaultPriorityRank`(`lyricproviderbuiltin.go`)排出来的先后**逐字同序**,
// 否则同一台机器在首次写盘前后表现不同(那个字段的注释也钉着这条)。
//
// 排序依据:前四个(酷狗 / 网易云 / QQ / LRCLIB)按实测的最终采用率排;后面几个
// **刻意不按采用率排**:它们接入得晚,统计时的缓存绝大多数早于它们存在,采用数低是样本偏差、
// 不是覆盖率结论,等各自跑满一段时间再拿数据说话。
// deezer 跟 lyricfind 数据同源(都是 LyricFind 供词),但两条管道各走各的接口:接它既是
// 给那家版权方补条后路,也因为 Deezer 的法语曲库覆盖更好,见 lyrimuse-engine/deezer.go 头注。
public enum LyricsSource: String, CaseIterable, Identifiable, Codable, Hashable {
    case kugou, netease, qq, lrclib, amll, lyricfind, kuwo, migu, deezer, applemusic, soda, vibe, genie, petitlyrics, zing, megalobiz, betterlyrics, unison
    public var id: Self { self }
    public var displayName: String { sourceDisplayName(rawValue) }
    public var color: Color { sourceColor(rawValue) }

    /// 「歌词来源」卡里的排列:中文用户中文源在前,其余用户国外源在前(规则见 `LyricsSourceRegion`)。
    /// 只是显示顺序,不影响「顺序优先」的优先级。
    static var settingsDisplayOrder: [LyricsSource] {
        let chineseFirst = LyricsSourceRegion.prefersChineseSources(
            appLanguageOverride: L10n.languageOverride, preferredLanguages: Locale.preferredLanguages)
        return LyricsSourceRegion.displayOrder(allCases.map(\.rawValue), chineseFirst: chineseFirst)
            .compactMap(LyricsSource.init(rawValue:))
    }
}

// 不放进枚举体里:selftest 按枚举体里的 case 行核对两侧源名单(contracts-settings「歌词源名单」),switch 的 case 行会被当成源。
extension LyricsSource {
    /// 「歌词来源」那一格悬停时说一句它是什么,口径同播放器卡的 `PlayerChoiceCard.about`。不写 `default`,新加的源漏了这句编译不过。
    public var about: String {
        switch self {
        case .kugou: return L10n.t("腾讯音乐旗下的音乐平台")
        case .netease: return L10n.t("网易旗下的音乐平台")
        case .qq: return L10n.t("腾讯旗下的音乐平台")
        case .lrclib: return L10n.t("免费开放的社区歌词库")
        case .amll: return L10n.t("社区人工校对的逐字歌词库")
        case .lyricfind: return L10n.t("加拿大的歌词版权公司，经由 YouTube Music 检索")
        case .kuwo: return L10n.t("腾讯音乐旗下的音乐平台")
        case .migu: return L10n.t("中国移动旗下的音乐平台")
        case .deezer: return L10n.t("法国的流媒体音乐平台，歌词由 LyricFind 提供")
        case .applemusic: return L10n.t("Apple Music 的官方歌词，连接账号后可用")
        case .soda: return L10n.t("字节跳动旗下的音乐平台")
        case .vibe: return L10n.t("韩国 Naver 旗下的音乐平台")
        case .genie: return L10n.t("韩国 KT 旗下的音乐平台")
        case .petitlyrics: return L10n.t("日本 SyncPower 运营的同步歌词服务")
        case .zing: return L10n.t("越南 VNG 旗下的音乐平台")
        case .megalobiz: return L10n.t("用户贡献的逐行歌词库")
        case .betterlyrics: return L10n.t("开源浏览器扩展 Better Lyrics 提供的歌词服务")
        case .unison: return L10n.t("Better Lyrics 运营的开放社区歌词库")
        }
    }
}

// 歌词译文的目标语言:机器翻译、以及能按语言给译文的歌词源(Apple Music、Deezer 等)都按它取。网易云 / QQ 音乐
// 这类源的译文固定是中文,不受它影响。rawValue 是 ISO 639-1 两位小写代码,繁体中文写 zh-hant(跟 system_language
// 同一写法);跟引擎 features.go 的 lyricsTranslationLanguageCodes 逐项一致(auto 除外)。
// .auto 的字面值原样写进共享 json,由引擎侧 resolveLyricsTranslationLanguage
// (features.go)按同一份文件里的 system_language 解析成具体代码;system_language 是这个 store
// 加载时读本机写进去的(`SystemLanguage`,见 FeatureFlagsFile.systemLanguage)。
// 跟随的是 macOS 系统语言而不是 App 界面语言:界面语言没覆盖到的母语,系统语言仍然如实反映。
public enum LyricsTranslationLanguage: String, CaseIterable, Identifiable, Codable {
    case auto
    case en, zh, zhHant = "zh-hant", ja, ko, es, fr, de, pt, it, ru, uk, ar, vi, th, hi, id, nl, pl, tr

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .auto: return L10n.t("跟随系统语言")
        case .en: return "English"
        case .zh: return "简体中文"
        case .zhHant: return "繁體中文"
        case .ja: return "日本語"
        case .ko: return "한국어"
        case .es: return "Español"
        case .fr: return "Français"
        case .de: return "Deutsch"
        case .pt: return "Português"
        case .it: return "Italiano"
        case .ru: return "Русский"
        case .uk: return "Українська"
        case .ar: return "العربية"
        case .vi: return "Tiếng Việt"
        case .th: return "ไทย"
        case .hi: return "हिन्दी"
        case .id: return "Bahasa Indonesia"
        case .nl: return "Nederlands"
        case .pl: return "Polski"
        case .tr: return "Türkçe"
        }
    }
}

// PlaybackPlayer 定义在 LyrimuseCore(见 Local/PlaybackPlayer.swift 与生成的
// Playback/PlaybackPlayer+Generated.swift)——MediaControlClient/LocalPlaybackSource 也需要
// 认这个类型,而它们在 LyrimuseCore、不能反向依赖这个(lyrimuse 主 App target)文件,所以
// 类型本身放在被依赖的下层,这里只是引用。
//
// displayName / tintColor / fallbackSymbolName / bundledIconResourceName 和两份顺序
// 清单,现在由 scripts/gen-players.py 从 shared/players.json 生成,在同目录的
// PlaybackPlayerMeta+Generated.swift —— 接一个新播放器改那份 JSON,不改这里。
// 留在这里的只有"按语言二选一"这条判断:它是逻辑,不是每播放器一行的数据。
extension PlaybackPlayer {
    /// 图标网格(引导页"选择播放器" + 设置页"播放器"卡)的摆放顺序,按
    /// `AppSettings.userReadsSimplifiedChinese` 排(界面语言手动选了按它,跟随系统看系统首选语言)——只影响这两处图标网格,不改 `allCases` 本身:这个类型别的消费点
    /// (`PlaybackCoordinator.allCases.first(where:)` 这类按 bundle id 查找)不关心顺序,
    /// 没有必要跟着这条语言判断联动。
    ///
    /// Apple Music 两种语境下都排第一(系统自带、认知成本最低),「自动识别」恒定垫底
    /// (它不是一个具体播放器,当兜底选项摆最后符合直觉)。中间四个按这批用户的实际
    /// 使用习惯排:简体中文语境下国内三家排在 Spotify 前面;非简体中文(含繁体中文/
    /// 英文等)语境反过来,Spotify 排到国内三家前面。两份清单本身在生成文件里。
    public static var displayOrder: [PlaybackPlayer] {
        AppSettings.userReadsSimplifiedChinese ? displayOrderForSimplifiedChinese : displayOrderDefault
    }
}

/// 「顺序优先」列表里的一行:一个歌词源、「播放器自带歌词」—— KKBOX、Spotify、Amazon Music、洛雪音乐自己缓存的那份,
/// 不是歌词源、没有开关,只占一个名次(reAMP 歌曲旁边的同名 .lrc 不在这一项里,引擎固定排最前)—— 或一个自定义歌词来源。
/// 落盘进 lyrics_source_order:「播放器自带歌词」写成 `playerLocalRawValue`,跟引擎 features.go `lyricsPriorityPlayerLocal`
/// 逐字相同;自定义歌词来源写成来源名 `plugin:<id>`,引擎照表里的位置取用登记着的那几个(priorityTiers)。
public enum LyricsPriorityEntry: Hashable, Identifiable {
    case source(LyricsSource)
    case playerLocal
    /// 一个自定义歌词来源,带的是插件 id。用户排过才在表里;停用时留在表里不显示,移除来源时去掉。
    case plugin(String)

    public static let playerLocalRawValue = "player_local"
    /// 没排过时的顺序:全部源(`LyricsSource.allCases`),再是「播放器自带歌词」,同引擎 resolveLyricsSourceOrder。
    public static var defaultOrder: [LyricsPriorityEntry] { LyricsSource.allCases.map(Self.source) + [.playerLocal] }

    public init?(rawValue: String) {
        if rawValue == Self.playerLocalRawValue {
            self = .playerLocal
        } else if let source = LyricsSource(rawValue: rawValue) {
            self = .source(source)
        } else if let id = LyricPluginSource.pluginID(rawValue), LyricPluginSource.isValidID(id) {
            self = .plugin(id)
        } else {
            return nil
        }
    }

    public var rawValue: String {
        switch self {
        case .source(let source): return source.rawValue
        case .playerLocal: return Self.playerLocalRawValue
        case .plugin(let id): return LyricPluginSource.sourceName(id: id)
        }
    }

    public var pluginID: String? {
        if case .plugin(let id) = self { return id }
        return nil
    }

    public var id: String { rawValue }

    public var source: LyricsSource? {
        if case .source(let source) = self { return source }
        return nil
    }
}

// "智能算法"=四源全查+打分取最高分(现有行为,见 lyrimuse-engine/enrich.go 的
// scoredLyricCandidates/pickLyricCandidate);"顺序优先"=按用户手排的顺序,取第一个
// 给出能用、没带扣分项(版本不符、时间轴错开等)的候选的源,不比较分数。
public enum LyricsSourceMode: String, CaseIterable, Identifiable, Codable {
    case smart, priority
    public var id: Self { self }
    public var displayName: String {
        switch self {
        case .smart: return L10n.t("智能算法")
        case .priority: return L10n.t("顺序优先")
        }
    }
}

// 上送 Last.fm 前怎么对待播放器报的标签(三档)。rawValue 必须跟引擎 features.go 的
// lastfmMatchSmart/Custom/Raw 常量逐字相同——两侧通过同一份 features.json 交换,引擎
// 只认这三个串,拼错就静默退回 raw。
//
// - smart:在 Last.fm 编目里找这首歌对应的条目,歌手和曲名都按那条发(引擎
//   lastfmcatalog.go)。等价于「自定义」下把改歌手、改曲名都打开。全新装机的默认档。
// - custom:曲名、歌手两个维度各自选,见 `LastfmTrackRule` / `LastfmArtistRule`(它们是
//   `lastfmMatchArtist` / `lastfmMatchTrack` / `lastfmMatchFirstArtistOnly` 三个落盘布尔的界面形状)。
// - raw:原样发播放器报的标签,一个字都不动、不打网络;老装机(features.json 已存在)的
//   默认档,两条默认值的分野见 `FeatureSettingsStore` 里 `isFreshInstall` 那段。
//
// **case 的声明顺序就是分段控件上从左到右的顺序**(Last.fm、ListenBrainz 两页「匹配模式」共用),所以「智能」写在最前。
// ListenBrainz 那一份(listenbrainz_write_mode)用同一组 rawValue,见引擎 resolveLBMatch。
// rawValue 才是跟引擎的契约,与顺序无关:重排不动已存的值,也不动两侧的默认档。
public enum LastfmMatchMode: String, CaseIterable, Identifiable, Codable {
    case smart, custom, raw
    public var id: Self { self }
    public var displayName: String {
        switch self {
        case .smart: return L10n.t("智能")
        case .custom: return L10n.t("自定义")
        case .raw: return L10n.t("原始")
        }
    }
    /// 「匹配模式」那一行标题下面的说明:只说选中的这一档,Last.fm、ListenBrainz 两页共用。
    public var explanation: String {
        switch self {
        case .smart: return L10n.t("采用 Last.fm 上收听人数最多的写法")
        case .custom: return L10n.t("分别设置歌名和歌手")
        case .raw: return L10n.t("按播放器报告的内容原样发送")
        }
    }
}

// 「自定义」档下曲名怎么发。**不是新的落盘契约** —— 它是 `lastfm_match_track` 那个布尔的
// 界面形状(catalog = true、raw = false),features.json 的字段一个没动,引擎侧
// resolveScrobbleTags 也不用跟着改。
//
// 做成选项而不是开关:「改写曲名」四个字没说出**改成什么**,开关只表达得了开/关,
// 选项能把「改用编目里的写法」和「原样发」两件事都摆在明面上。
public enum LastfmTrackRule: String, CaseIterable, Identifiable, Codable {
    case catalog, raw
    public var id: Self { self }
    public var displayName: String {
        switch self {
        case .catalog: return L10n.t("匹配条目")
        case .raw: return L10n.t("原始")
        }
    }
    public var explanation: String {
        switch self {
        case .catalog: return L10n.t("采用 Last.fm 收录的写法，未收录时按原样发送")
        case .raw: return L10n.t("按播放器报告的内容原样发送")
        }
    }
}

// 「自定义」档下歌手怎么发。同样是既有两个布尔(`lastfm_match_artist` /
// `lastfm_match_first_artist_only`)的界面形状,不是新契约。
//
// 这三档**互斥**,而盘上那两个布尔还能表达出第四种组合(两个都 true =「先按编目匹配,
// 匹配不到再截第一位」)。界面不再产出这种组合;读到它时按 `.catalog` 显示 —— 匹配本来就
// 优先、截断只是它的兜底 —— 用户下一次拨动就会把它归一掉。
public enum LastfmArtistRule: String, CaseIterable, Identifiable, Codable {
    case catalog, firstOnly, raw
    public var id: Self { self }
    public var displayName: String {
        switch self {
        case .catalog: return L10n.t("匹配条目")
        case .firstOnly: return L10n.t("仅第一位")
        case .raw: return L10n.t("原始")
        }
    }
    /// 「仅第一位」对已匹配到条目的歌不截取(引擎 resolveScrobbleTags),这一条不写进界面,见 12 章决策 221。
    public var explanation: String {
        switch self {
        case .catalog: return L10n.t("采用 Last.fm 收录的写法，未收录时按原样发送")
        case .firstOnly: return L10n.t("合唱歌曲仅发送第一位歌手")
        case .raw: return L10n.t("按播放器报告的内容原样发送")
        }
    }
}

// Last.fm scrobble 时点:一次收听听到哪里才记到 Last.fm。rawValue 必须跟引擎
// features.go 的 scrobblePointHalf/75/90/End 常量逐字相同——两侧通过同一份 features.json 交换,
// 引擎只认这四个串,拼错就静默退回官方规则。
//
// - half("50"):官方规则,曲长一半或 4 分钟,先到为准(默认)。Last.fm 和 ListenBrainz 的官方规则相同。
// - threeQuarters("75") / ninety("90"):听满曲长的 75% / 90%,纯按已播时长算,不套 4 分钟上限。
// - end("end"):一直放到结尾才记,中途切歌不记(判据见引擎 poller.go sessionEndedNaturally)。
//
// Last.fm(lastfm_scrobble_point)和 ListenBrainz(listenbrainz_scrobble_point)各存一份、共用这个枚举,
// 网页中继照旧在官方阈值那一刻提交。官方规则是下限,所以没有低于一半的档;曲长未知时按官方规则。
public enum LastfmScrobblePoint: String, CaseIterable, Identifiable, Codable {
    case half = "50", threeQuarters = "75", ninety = "90", end
    public var id: Self { self }
    public var displayName: String {
        switch self {
        case .half: return "50%"
        case .threeQuarters: return "75%"
        case .ninety: return "90%"
        case .end: return L10n.t("曲终")
        }
    }
    /// 时机那一行标题下面的说明,Last.fm、ListenBrainz 两页共用:译文不写 scrobble / 提交这类只属于一边的动词。
    public var explanation: String {
        switch self {
        case .half: return L10n.t("播放一半或满 4 分钟时记录，以先到者为准")
        case .threeQuarters, .ninety: return String(format: L10n.t("播放达到 %@ 时记录"), displayName)
        case .end: return L10n.t("完整播放后才记录，中途切歌不记录")
        }
    }
}

// lyrimuse-features.json 的形状(引擎侧 features.go 的 featureFlagsFile 读同一份文件)。所有字段可选:
// nil = 文件里没写。这份文件只有 App 写:load() 每次把缺项补上默认值、把旧写法(下面标了遗留字段 / 迁移标记的
// 那几个键)改成新写法,跟盘上不一样就当场整份写回;引擎只认文件,不自己补默认值、跑迁移。
// 这个版本不认识的键原样保留(见 FeatureSettingsStore.document)。
struct FeatureFlagsFile: Codable, Equatable {
    // player:**遗留字段**(被下面的 players 取代)。旧版本只能选一个播放器时写的就是这个键;players 缺失时
    // load() 把它当迁移前的选择读一次,整份写回时这个键随之删掉。引擎不认它。
    var player: String?
    // players:可多选的播放器集合,PlaybackPlayer 的 rawValue 数组(见 PlaybackPlayer 注释,LyrimuseCore)。
    // LyrimuseCore 的 PlaybackPlayerPreference.selected 每次轮询直接读这个键(它在 LyrimuseCore,没法订阅这个
    // store 的 @Published);引擎侧对应 featureFlagsFile.Players,按 mtime 热重读。
    var players: [String]?
    var albumPrefetch: Bool?
    /// 歌词定下来之后要不要跟着算法/打分升级在后台自动换掉。缺失 = true(现状)。
    var lyricsAutoUpgrade: Bool?
    var lyricsSingleFileAlbum: Bool?
    /// 手动补搜 / 全量扫库两首之间隔几秒。缺失 = 5 秒(引擎 lyricsManualSweepGap)。
    var lyricsSweepGapSecs: Int?
    var lyricsMachineTranslation: Bool?
    /// 「翻译来源」列表,按顺序、每项带开关(Core `TranslationEngineList`)。缺失 = 由下面三个旧键推出来。
    var lyricsTranslationEngines: [TranslationEngineEntry]?
    /// 三个旧键:没有列表时 load() 用它们推出列表;有了列表就不再看它们。前两个整份写回时照列表写推导值(装回旧版时
    /// 「只用本机翻译」不丢、歌词不会因此发给联网翻译),lyricsTranslationService 只读不写。见 10 章决策 102。
    var lyricsBergamotTranslation: Bool?
    var lyricsTranslationOnDeviceOnly: Bool?
    var lastfmMirrorScrobble: Bool?
    /// 上送匹配档位,LastfmMatchMode 的 rawValue("smart"/"custom"/"raw")。缺失时 load() 顺着下面两个遗留字段迁移。
    var lastfmMatchMode: String?
    /// 下面三个只在 `custom` 档下读(另两档的值由档位本身决定)。都缺失时按 false ——
    /// fail-closed 跟其余"改变上送内容"的开关一致。
    var lastfmMatchArtist: Bool?
    var lastfmMatchTrack: Bool?
    var lastfmMatchFirstArtistOnly: Bool?
    /// **遗留字段**(被上面的 lastfmMatchMode 取代,只留着给一次性迁移用):
    /// `smart` 与 智能、`all` 与 原始、`first` 与 自定义且只开「合唱只发第一位」。
    var lastfmScrobbleArtistMode: String?
    /// **更早的遗留字段**(二态开关,被 lastfmScrobbleArtistMode 取代):true 与 旧的 `first`。
    /// 迁移链因此是两级:这个 → ArtistMode → MatchMode。这两个键整份写回时删掉,引擎不认。
    var lastfmScrobbleFirstArtistOnly: Bool?
    /// 短于 30 秒的曲目也 scrobble 到 Last.fm。**默认 false = 现状**(Last.fm 官方规则要求曲目长于
    /// 30 秒)。只管 Last.fm(含给它兜底的本地收听日志/回填),ListenBrainz 看 listenBrainzShortTracks —— 见
    /// 引擎 poller.go tooShortForLastfm / tooShortForLB。
    var scrobbleShortTracks: Bool?
    /// Last.fm scrobble 时点,LastfmScrobblePoint 的 rawValue("50"/"75"/"90"/"end")。缺失 = 官方规则。
    /// 只管 Last.fm,见枚举注释。
    var lastfmScrobblePoint: String?
    var weeklyDigest: Bool?
    // 见 lyrimuse-engine/daily.go——独立于 weeklyDigest 的开关,两个可以同时开、只开一个、
    // 或都不开。
    var dailyDigest: Bool?
    // "lastfm"/"listenbrainz"/缺省(空字符串)——两个 cadence 各自用哪个账号的数据源,
    // 缺省时按 lyrimuse-engine/digest.go 的 resolveDigestSource 规则(两个都配了→lastfm,
    // 只配了一个→用那个,都没配→这个功能没法跑)自动判定,不是"缺省当 lastfm 处理"
    // 这么简单,所以特意不给非空默认值。两个 cadence 都能自己选数据源,是因为
    // Last.fm 的周榜接口其实接受任意 from/to,不是只认它自己的官方周边界。
    var weeklyDigestSource: String?
    var dailyDigestSource: String?
    // 见 lyrimuse-engine/calendardigest.go——每月 / 年度听歌小结,跟周报、日报都是独立开关;数据源
    // 字段同上,缺省交给 resolveDigestSource。
    var monthlyDigest: Bool?
    var yearlyDigest: Bool?
    var monthlyDigestSource: String?
    var yearlyDigestSource: String?
    /// 四档报告里歌手、专辑、歌曲各列前几名(推送提醒页「每类列出」),1～10,缺失 = 3。见 Core `DigestTopN`、
    /// 引擎 digest.go 的 digestTopN。
    var digestTopN: Int?
    /// 四档报告的推送时间(推送提醒页「推送时间」),本地时间 "HH:MM",缺失 = 22:00。见 Core `DigestPushTime`、引擎 digestschedule.go。
    var digestPushTime: String?
    /// 四档报告的自定义标题和正文,跟默认一样的那一段不写。界面上已不再编辑它,渠道「报告内容」还没选过时沿用
    /// (Core `DigestStyle`、引擎 digeststyle.go)。见 Core `DigestTemplate`、引擎 digesttemplate.go。缺失 = 按默认推。
    var digestTemplate: DigestTemplateFile?
    var lyricsSources: [String]?
    /// **迁移标记,不是开关**,只 App 读。lyrics_sources 是白名单,而老配置写的时候后来加的源还不存在,列表里
    /// 不可能有它 —— 直接按白名单办等于对所有老用户默认关闭,而"没列出"在这里的真实含义是"当时没这个选项"。
    ///
    /// 所以:标记缺失 = 那个源加进来之前的老配置,load() 把它补进启用集合,随整份写回落盘;保存时每个标记都按
    /// 集合如实写(见 currentSnapshot),之后完全以 lyricsSources 为准,用户取消勾选才不会被补回来。每个源各自
    /// 一个标记、各自判断:一份配置可能在 amll 之后、lyricfind 之前保存过。引擎只认 lyrics_sources。
    var amllLyrics: Bool?
    var lyricFindLyrics: Bool?
    var kuwoLyrics: Bool?
    var miguLyrics: Bool?
    var deezerLyrics: Bool?
    var appleMusicLyrics: Bool?
    var sodaLyrics: Bool?
    var vibeLyrics: Bool?
    var genieLyrics: Bool?
    var petitLyrics: Bool?
    var zingLyrics: Bool?
    var megalobizLyrics: Bool?
    var betterLyricsLyrics: Bool?
    var unisonLyrics: Bool?
    var lyricsSourceMode: String?
    var lyricsSourceOrder: [String]?
    // 放本机文件时先用文件自带的歌词。nil = 没写过,按匹配算法取缺省(见 effectivePreferLocalFileLyrics)。
    var preferLocalFileLyrics: Bool?
    // 实验室「自动写入歌曲文件」:正在放的本地文件的歌词定下来后由引擎写进文件(lyricsautowriteback.go)。nil = 关。
    var lyricsAutoWriteback: Bool?
    // 实验室「覆盖其他软件写入的歌词」:自动写入时连别的软件写的歌词也换掉(引擎先备份原歌词)。nil = 关。
    var lyricsAutoWritebackOverwrite: Bool?
    // 实验室「自定义歌词来源」:`{"plugins": [开着的插件 id], …}`,引擎 features.go resolveLyricPlugins 读。
    // 整段原样保留(LyricPluginsSetting),App 只改它认识的子键;nil = 文件里没有这个键,写回时也不写。
    var lyricPlugins: LyricPluginsSetting?
    var lyricsDir: String?
    // 歌词文件夹里逐字歌词写成哪几种格式(LyricsWordFormat 的值),第一个是主格式。nil = 只写 YRC。
    var lyricsWordFormats: [String]?
    // 动态封面从哪几处找(MotionCoverSource 的值)。nil = 两处都找。
    var motionCoverSources: [String]?
    // "auto"(跟随系统语言,默认)或具体 ISO 639-1 代码("en"/"zh"/"ja"...)——见
    // LyricsTranslationLanguage 注释,引擎侧负责把 "auto" 解析成具体代码。
    var lyricsTranslationLanguage: String?
    /// 本机系统语言(`SystemLanguage.current()`),引擎解析上面的 "auto" 用。描述的是这台机器而不是偏好:
    /// 加载时跟本机对不上就单独改写这一个键(见 `writeSystemLanguage`),配置包导出时去掉、导入时换成本机的值。
    var systemLanguage: String?
    /// 听歌报告的语言 = 界面语言(`ReportLanguage.ui`),引擎按它写报告(digestlang.go)。加载时跟界面语言对不上就随整份
    /// 写回;界面语言换了单独改写(`followReportLanguage`)。
    var reportLanguage: String?
    /// **遗留字段**:「跟随播放器启动」还是一个总开关时写的布尔。只有它、没有下面的列表时,load() 按它迁移成列表
    /// (PlayerLinkage.migratedLaunchSet),整份写回时这个键随之删掉。引擎不认它。
    var launchLyrimuseOnMusicOpen: Bool?
    /// 「跟随播放器启动」逐播放器勾选(PlaybackPlayer.rawValue 列表),空列表 = 不跟随。引擎照它盯播放器进程
    /// (lyrimuse-engine/companionlaunch.go)。反方向("打开 Lyrimuse 时启动播放器")是 AppSettings 自己的设置,不在这份文件里。
    var launchLyrimuseOnPlayers: [String]?
    /// 用户显式信任的「未知播放器」:bundle id → 界面显示名(反查不到 App 名时是空串)。
    /// 语义见 LyrimuseCore 的 TrustedPlayers —— 为什么是"信任列表"而不是"一律接受",
    /// 那份注释里写了(白名单同时挡着打卡,一律接受会把视频/播客写进永久收听历史)。
    var trustedPlayers: [String: String]?
    /// 「音乐 App」格子版本浮层里关掉的版本(bundle id 列表)。缺失 / 空 = 全部版本都认。只有 App / Core 读
    /// (`PlayerVariants`、`PlaybackPlayerPreference`),引擎不做这道门控。
    var playerVariantsOff: [String]?
    /// **不** scrobble 到 Last.fm 的播放器(bundle id 列表)。缺失 / 空 = 全部上送。
    /// 只管 Last.fm(含给它兜底的本地收听日志与 now-playing),ListenBrainz 不受影响。与引擎的
    /// featureFlagsFile.LastfmExcludedBundles 一一对应,语义见那边 lastfmexclude.go 头注。
    var lastfmExcludedBundles: [String]?
    /// **不**提交到 ListenBrainz 的播放器(bundle id 列表),ListenBrainz 页「提交收听的播放器」。缺失 / 空 = 全部提交。跟
    /// lastfmExcludedBundles 各管各的,与引擎的 featureFlagsFile.ListenBrainzExcludedBundles 一一对应(lastfmexclude.go 头注)。
    var listenBrainzExcludedBundles: [String]?
    /// ListenBrainz 页头「提交收听到 ListenBrainz」,缺失 = true。关着时引擎什么都不发,收听只记本机,见引擎 features.go。
    var listenBrainzSubmit: Bool?
    /// ListenBrainz 页「规则」段「提交短于 30 秒的曲目」,缺失 = false,跟 scrobbleShortTracks 各管各的。
    var listenBrainzShortTracks: Bool?
    /// ListenBrainz 的提交时机,LastfmScrobblePoint 的 rawValue,缺失 = 官方规则。
    var listenBrainzScrobblePoint: String?
    /// ListenBrainz「匹配模式」,LastfmMatchMode 的 rawValue,缺失 = smart。旧值 "match"(MusicBrainz 写法那一档)
    /// load() 迁成 custom、歌名歌手都匹配条目。下面三个跟 lastfmMatch* 同义,落盘的是按档位算出的有效值。
    var listenBrainzWriteMode: String?
    var listenBrainzMatchArtist: Bool?
    var listenBrainzMatchTrack: Bool?
    var listenBrainzMatchFirstArtistOnly: Bool?
    /// 歌曲实体阶段 1:「第 N 次收听」的写法族并上实体、「⋯」菜单链接向同一首歌的其它写法借(18 章决策 9、10);单曲偏移按
    /// 同一首歌读穿(决策 27)。缺失 = 开;设置界面不露出来,排查时手改文件关掉。只 App 读(启动时),引擎 features.go 声明
    /// 同名键只为两侧键镜像契约。
    var songEntityPhase1: Bool?
    /// 歌曲实体阶段 3:同一首歌的条目共用歌词(设置 › 歌词来源「同曲条目共用歌词」,18 章决策 26、49、56)。缺失 = 开,
    /// 跟引擎 features.go 的默认值一致;引擎每分钟看一次,关掉时把同步过的条目按留底恢复。
    var songEntityShareLyrics: Bool?
    /// 设置 › 通用 › 网络 › 代理,NetworkProxyMode 的 rawValue。引擎 networkproxy.go 读,缺失按 auto。
    var networkProxy: String?
    /// 「使用自己的翻译服务」选中的那家,只读不写,见 lyricsTranslationEngines。
    var lyricsTranslationService: String?
    /// 手动档的代理服务器,原样存(NetworkProxyServer.isValid 不过的不存)。空 = 没填。
    var networkProxyServer: String?
    /// 两页「规则」段收听同步那一行下面的「自动同步」,值是打开的那一刻(Unix 秒),缺失 = 关。App 按它每小时起一轮
    /// `sync-listens -auto`(ListenSyncService);引擎读 Last.fm → ListenBrainz 那个,开着时桥接不再转发完成收听。见 12 章决策 161。
    var listenSyncAutoLastfmToListenBrainzSince: Int64?
    var listenSyncAutoListenBrainzToLastfmSince: Int64?
    /// 「网页播放器」配对关系的镜像:平台 id → 浏览器 bundle id(已排序)。真源是 AppSettings.browserPlatformPairs,
    /// 这里只为让引擎知道 —— 它那几路网页平台探针只对配对过的浏览器跑(引擎 browserpairs.go)。
    /// 缺失 = 还没写过,引擎沿用所有浏览器都探;空对象 = 一个都没配。
    var browserPlatformPairs: [String: [String]]?

    /// CaseIterable 是为了让 `knownFileKeys` 能自动跟着字段增删走 —— 手工维护第二份
    /// 键名清单迟早会跟这里对不上,而对不上的后果正是下面要修的那种静默丢数据。
    enum CodingKeys: String, CodingKey, CaseIterable {
        case player
        case players
        case albumPrefetch = "album_prefetch"
        case lyricsAutoUpgrade = "lyrics_auto_upgrade"
        case lyricsSingleFileAlbum = "lyrics_single_file_album"
        case lyricsSweepGapSecs = "lyrics_sweep_gap_secs"
        case lyricsMachineTranslation = "lyrics_machine_translation"
        case lyricsTranslationEngines = "lyrics_translation_engines"
        case lyricsBergamotTranslation = "lyrics_bergamot_translation"
        case lyricsTranslationOnDeviceOnly = "lyrics_translation_on_device_only"
        case lastfmMirrorScrobble = "lastfm_mirror_scrobble"
        case lastfmMatchMode = "lastfm_match_mode"
        case lastfmMatchArtist = "lastfm_match_artist"
        case lastfmMatchTrack = "lastfm_match_track"
        case lastfmMatchFirstArtistOnly = "lastfm_match_first_artist_only"
        case lastfmScrobbleArtistMode = "lastfm_scrobble_artist_mode"
        case lastfmScrobbleFirstArtistOnly = "lastfm_scrobble_first_artist_only"
        case scrobbleShortTracks = "scrobble_short_tracks"
        case lastfmScrobblePoint = "lastfm_scrobble_point"
        case weeklyDigest = "weekly_digest"
        case dailyDigest = "daily_digest"
        case weeklyDigestSource = "weekly_digest_source"
        case dailyDigestSource = "daily_digest_source"
        case monthlyDigest = "monthly_digest"
        case yearlyDigest = "yearly_digest"
        case monthlyDigestSource = "monthly_digest_source"
        case yearlyDigestSource = "yearly_digest_source"
        case digestTopN = "digest_top_n"
        case digestPushTime = "digest_push_time"
        case digestTemplate = "digest_template"
        case lyricsSources = "lyrics_sources"
        case amllLyrics = "amll_lyrics"
        case lyricFindLyrics = "lyricfind_lyrics"
        case kuwoLyrics = "kuwo_lyrics"
        case miguLyrics = "migu_lyrics"
        case deezerLyrics = "deezer_lyrics"
        case appleMusicLyrics = "applemusic_lyrics"
        case sodaLyrics = "soda_lyrics"
        case vibeLyrics = "vibe_lyrics"
        case genieLyrics = "genie_lyrics"
        case petitLyrics = "petitlyrics_lyrics"
        case zingLyrics = "zing_lyrics"
        case megalobizLyrics = "megalobiz_lyrics"
        case betterLyricsLyrics = "betterlyrics_lyrics"
        case unisonLyrics = "unison_lyrics"
        case lyricsSourceMode = "lyrics_source_mode"
        case lyricsSourceOrder = "lyrics_source_order"
        case preferLocalFileLyrics = "prefer_local_file_lyrics"
        case lyricsAutoWriteback = "lyrics_auto_writeback"
        case lyricsAutoWritebackOverwrite = "lyrics_auto_writeback_overwrite"
        case lyricPlugins = "lyric_plugins"
        case lyricsDir = "lyrics_dir"
        case lyricsWordFormats = "lyrics_word_formats"
        case motionCoverSources = "motion_cover_sources"
        case lyricsTranslationLanguage = "lyrics_translation_language"
        case systemLanguage = "system_language"
        case reportLanguage = "report_language"
        case launchLyrimuseOnMusicOpen = "launch_lyrimuse_on_music_open"
        case launchLyrimuseOnPlayers = "launch_lyrimuse_on_players"
        case trustedPlayers = "trusted_players"
        case playerVariantsOff = "player_variants_off"
        case lastfmExcludedBundles = "lastfm_excluded_bundles"
        case listenBrainzExcludedBundles = "listenbrainz_excluded_bundles"
        case listenBrainzSubmit = "listenbrainz_submit"
        case listenBrainzShortTracks = "listenbrainz_short_tracks"
        case listenBrainzScrobblePoint = "listenbrainz_scrobble_point"
        case listenBrainzWriteMode = "listenbrainz_write_mode"
        case listenBrainzMatchArtist = "listenbrainz_match_artist"
        case listenBrainzMatchTrack = "listenbrainz_match_track"
        case listenBrainzMatchFirstArtistOnly = "listenbrainz_match_first_artist_only"
        case browserPlatformPairs = "browser_platform_pairs"
        case songEntityPhase1 = "song_entity_phase1"
        case songEntityShareLyrics = "song_entity_share_lyrics"
        case networkProxy = "network_proxy"
        case lyricsTranslationService = "lyrics_translation_service"
        case networkProxyServer = "network_proxy_server"
        case listenSyncAutoLastfmToListenBrainzSince = "listen_sync_auto_lfm2lb_since"
        case listenSyncAutoListenBrainzToLastfmSince = "listen_sync_auto_lb2lfm_since"
    }

    /// 这个版本认识的全部 JSON 键。见 FeatureSettingsStore.unknownFileKeys 的注释。
    static let knownFileKeys: Set<String> = Set(CodingKeys.allCases.map(\.rawValue))
}

// "歌词"tab 的纯行为开关(lyrics/albumPrefetch 等)和"账号连接"tab 里各张
// 账号卡片的开关(lastfmMirrorScrobble/weeklyDigest)共用同一份数据层——读写
// 数据目录里的 lyrimuse-features.json,跟
// lyrimuse-engine/features.go 是同一份共享文件的两侧独立实现。Last.fm 桥接
// (读 Last.fm 转发进 ListenBrainz + 喂网页"正在播放")没有独立开关——
// Last.fm 桥接凭据 + ListenBrainz 账号都配好就自动生效,跟引擎侧
// poller.go 的 bridge() 判断条件一致,见那边的注释。
//
// 这个 store 里的每一个开关都是"改了立刻保存"——Binding 的 set 里包一层
// `Task { await features.save() }`,持久化+重启挪到后台执行,但从用户视角"点开关
// 立刻生效"这个体验不变(不需要等;设置窗口底部有一条**不阻塞**的状态条
// EngineApplyStatusBar:重启进行中一行小字、重启失败给原因和「重试」、后台服务被主动停用给
// 中性提示)。"账号连接"tab 底部那条
// 批量保存栏(isDirty/saveBar)管的是 ConfigStore 的文本/密钥字段,跟这个 store 的开关
// 无关,不要混为一谈。
@MainActor
public final class FeatureSettingsStore: ObservableObject {
    public static let shared = FeatureSettingsStore()

    // 本地播放状态读取哪个 App(集合,可多选)——默认**{自动识别}**。
    //
    // features.json 还不存在时(全新安装)load() 把各项初值整份写进文件,引擎照文件走。
    //
    // 保证非空——UI 层(播放器卡片网格)负责不让用户把最后一个选项也取消勾选,跟
    // LyrimuseCore 的 PlaybackPlayerPreference.selected/引擎的 resolvePlayers
    // 同一份"选中集合永远至少有一个成员"的不变量。
    @Published public var players: Set<PlaybackPlayer> = [.auto]

    /// 点一下切换这个播放器的选中状态,并落盘。设置页「播放器」卡和引导页「选择播放器」
    /// 那一步共用这一份(两处各写一遍就有两份"最后一个能不能取消"的判断)。
    ///
    /// 「自动识别」跟具体播放器不是互斥关系,可以一起勾——见 PlaybackPlayerPreference
    /// 的注释,勾了自动识别之后它按超集处理,不会因为同时也勾了具体播放器就退化。
    ///
    /// **不能取消到空集**:选中集合永远至少留一个,跟上面那条"保证非空"的不变量以及
    /// LyrimuseCore `PlaybackPlayerPreference.selected` / 引擎 `resolvePlayers` 对称
    /// —— 真放任清空,下一次引擎重启读到的会是"什么都没选"这个非法状态(两侧都会
    /// 各自兜底成 auto,但界面会有一瞬间显示"什么都没选中",观感是错的)。
    /// 判断本体在 `Set<PlaybackPlayer>.toggling`(selftest players 组钉着)。
    @MainActor
    public func togglePlayer(_ player: PlaybackPlayer) {
        let next = players.toggling(player)
        guard next != players else { return }
        players = next
        Task { await save() }
    }

    /// 版本浮层里拨一个版本的开关并落盘,规则在 `PlayerVariants.toggling`(关掉最后一个开着的版本 = 取消勾选整款);拨不了
    /// 什么都不做。当场同步给 Core 的门控,不等下一拍读盘。见 02 章决策 362。
    @MainActor
    public func setPlayerVariant(_ bundleID: String, on: Bool) {
        guard let next = PlayerVariants.toggling(bundleID, on: on, players: players, off: effectivePlayerVariantsOff)
        else { return }
        let catalogIDs = Set(PlayerVariants.catalog.values.flatMap { $0.map(\.bundleID) })
        players = next.players
        playerVariantsOff = playerVariantsOff.subtracting(catalogIDs).union(next.off)
        PlayerVariants.note(playerVariantsOff)
        Task { await save() }
    }

    /// 动态封面勾上 / 取消一处来源并落盘,最后一处取消不掉。引擎热重读后跳过关掉的那几支,App 当场按来源筛(PlaybackCoordinator)。
    @MainActor
    public func toggleMotionCoverSource(_ source: MotionCoverSource) {
        let next = motionCoverSources.toggling(source)
        guard next != motionCoverSources else { return }
        motionCoverSources = next
        Task { await save() }
    }

    /// 一次勾上好几个(设置页「音乐 App」卡头的「全选」),只落一次盘。不顺带要自动化权限:逐个要会在后台
    /// 把好几个播放器一起拉起来、连弹好几个系统框;缺的权限「权限与服务」那段会列出来。
    @MainActor
    public func selectPlayers(_ added: Set<PlaybackPlayer>) {
        let next = players.union(added)
        guard next != players else { return }
        players = next
        Task { await save() }
    }

    /// 预解析待播曲目。字段名和 json 键(`album_prefetch`)是这个功能只预取
    /// 「同一张专辑里其它曲目」时起的,语义**已经扩到整条播放队列**(见
    /// lyrimuse-engine/upcoming.go)。不改名是刻意的:改了就要多一个迁移标记,迁移标记漏写一边
    /// 就会静默出错,为一个纯内部的名字不值得。
    @Published public var albumPrefetch = true
    /// 「自动跟进算法升级」——关掉之后,已经选定的歌词不再被后台的重打分/升级重搜换掉。
    @Published public var lyricsAutoUpgrade = true
    @Published public var lyricsSingleFileAlbum = false
    /// 「同曲条目共用歌词」。改了立刻同步给 EnrichCacheReader(歌词管理里两份手改的提示、纯音乐作用到共享组的说明看它)。
    @Published public var songEntityShareLyrics = true {
        didSet { EnrichCacheReader.sharesEntityLyrics = songEntityShareLyrics }
    }
    /// 「扫描间隔」:手动补搜和全量扫库两首之间等几秒(后台自动补空另有自己的 15 秒,不受它管)。
    /// 可选档跟引擎 lyricsSweepGapChoices 逐个相同;2 秒是建议的最快值,更快的档界面上标「可能被限流」。
    @Published public var lyricsSweepGapSecs = FeatureSettingsStore.lyricsSweepGapDefault
    public static let lyricsSweepGapChoices = [1, 2, 3, 5, 10]
    public static let lyricsSweepGapDefault = 5
    public static let lyricsSweepGapFastestRecommended = 2
    // 这几个都要连一个外部账号才有意义,默认关闭。
    // 歌词源没带社区译文时,自己补一份翻译。默认关:优先走系统端上翻译(不联网),
    // 但在 macOS 26 以下、或语言包没装时会退到网络翻译服务,那条路会把歌词正文发出去,
    // 该由用户显式同意 —— 现有的九个歌词源只发歌手/歌名。
    @Published public var lyricsMachineTranslation = false
    /// 「翻译来源」:机翻链按它的顺序问开着的那几家。始终是全部已知来源的一个排列,外加这一版不认识的 id。引擎热重读。
    @Published public var translationEngines = TranslationEngineList.migrated(bergamot: nil, onDeviceOnly: nil, service: nil)
    @Published public var lastfmMirrorScrobble = false
    /// 初值 .raw(原样发)是老机器的默认。语义与取舍见引擎 lastfm.go 的 resolveScrobbleTags:ListenBrainz
    /// 文档要求合唱 credit "include them all";折叠会丢信息且不可逆,不折叠最坏只是 Last.fm 上多一个听众很少的
    /// 合唱条目 —— 代价不对称。
    ///
    /// **全新装机默认 .smart**:只在 load() 里"文件不存在"那条路径上、且 `isFreshInstall` 成立时抬档,随整份默认值
    /// 一起写进文件。这个初值**不能**直接改成 .smart:features.json 损坏时界面也停在它上面,那种机器几乎必然是
    /// 老用户,改了就等于背着他折叠合唱串。
    @Published public var lastfmMatchMode: LastfmMatchMode = .raw
    /// 「自定义」档的三个维度。 只在 `lastfmMatchMode == .custom` 时有意义 ——
    /// 另两档由档位本身决定(智能 = 改歌手+改曲名、原始 = 全不改),写盘时由
    /// `currentSnapshot` 按档位算出该落什么,不直接用这三个值。
    @Published public var lastfmMatchArtist = false
    @Published public var lastfmMatchTrack = false
    @Published public var lastfmMatchFirstArtistOnly = false

    /// 上面那三个布尔的界面形状:曲名一维、歌手一维。界面只绑这两个,布尔本身仍是
    /// 落盘契约、也仍是 `effectiveMatch*` 的输入 —— 所以引擎那侧一个字都不用改。
    ///
    /// 歌手那一维把「改写歌手」和「合唱只发第一位」合成了互斥的三档(理由见
    /// `LastfmArtistRule`)。setter 每次都把两个布尔一起写,不会留下半旧半新的组合。
    public var lastfmTrackRule: LastfmTrackRule {
        get { lastfmMatchTrack ? .catalog : .raw }
        set { lastfmMatchTrack = newValue == .catalog }
    }
    public var lastfmArtistRule: LastfmArtistRule {
        get {
            if lastfmMatchArtist { return .catalog }
            return lastfmMatchFirstArtistOnly ? .firstOnly : .raw
        }
        set {
            lastfmMatchArtist = newValue == .catalog
            lastfmMatchFirstArtistOnly = newValue == .firstOnly
        }
    }

    /// 三个维度**按档位算出来的有效值** —— 落盘、以及任何"实际会怎么发"的判断都用它们,
    /// 别直接读上面那三个 @Published(那三个只是「自定义」档的界面状态)。
    /// 跟引擎 `resolveLastfmMatch` 是同一份规则,两侧要一起改。
    public var effectiveMatchArtist: Bool {
        switch lastfmMatchMode {
        case .smart: return true
        case .custom: return lastfmMatchArtist
        case .raw: return false
        }
    }
    public var effectiveMatchTrack: Bool {
        switch lastfmMatchMode {
        case .smart: return true
        case .custom: return lastfmMatchTrack
        case .raw: return false
        }
    }
    public var effectiveMatchFirstArtistOnly: Bool {
        lastfmMatchMode == .custom && lastfmMatchFirstArtistOnly
    }
    /// 默认 false:短于 30 秒不记(Last.fm 官方规则)。
    @Published public var scrobbleShortTracks = false
    /// 默认 .half:官方规则那一刻就发。
    @Published public var lastfmScrobblePoint: LastfmScrobblePoint = .half
    @Published public var weeklyDigest = false
    @Published public var dailyDigest = false
    // 空字符串 = 用户没手动选过,交给 AccountLinkingTab 的 resolvedDigestSource 按
    // "已配置的账号"自动判定要不要显示成"lastfm"/"listenbrainz"，这里只负责持久化
    // 用户一旦手动选过之后的显式值。
    @Published public var weeklyDigestSource = ""
    @Published public var dailyDigestSource = ""
    @Published public var monthlyDigest = false
    @Published public var yearlyDigest = false
    @Published public var monthlyDigestSource = ""
    @Published public var yearlyDigestSource = ""
    /// 见 FeatureFlagsFile.digestTopN。恒在 `DigestTopN.range` 里。
    @Published public var digestTopN = DigestTopN.defaultValue
    /// 见 FeatureFlagsFile.digestPushTime。零点起的分钟数。
    @Published public var digestPushMinutes = DigestPushTime.defaultMinutes
    /// 见 FeatureFlagsFile.digestTemplate。跟默认一样的那一段是空串。
    @Published public var digestTemplate = DigestTemplate()
    @Published public var lyricsSources: Set<LyricsSource> = Set(LyricsSource.allCases)
    @Published public var lyricsSourceMode: LyricsSourceMode = .smart
    /// 「优先用歌曲文件自带的歌词」写进文件的值;nil = 没碰过开关。界面和行为都看 `effectivePreferLocalFileLyrics`。
    @Published public var preferLocalFileLyrics: Bool?
    /// 实验室「自动写入歌曲文件」,默认关。见 FeatureFlagsFile.lyricsAutoWriteback。
    @Published public var lyricsAutoWriteback = false
    /// 实验室「覆盖其他软件写入的歌词」,默认关,只在 `lyricsAutoWriteback` 开着时起作用。见 FeatureFlagsFile.lyricsAutoWritebackOverwrite。
    @Published public var lyricsAutoWritebackOverwrite = false
    /// 实验室「自定义歌词来源」那一项,nil = 文件里没有(没用过)。见 FeatureFlagsFile.lyricPlugins。
    @Published public var lyricPlugins: LyricPluginsSetting?
    /// 设置里有没有开着的自定义歌词来源。只看名单,不读来源目录;引擎干不干活看的是同一件事。
    public var anyLyricPluginOn: Bool { lyricPlugins?.anyOn ?? false }
    /// 没碰过开关时跟着匹配算法:顺序优先为开(同名 .lrc 一直排第一),智能算法为关。引擎 resolvePreferLocalFileLyrics
    /// 同一条规则,见 09 章决策 346。
    public var effectivePreferLocalFileLyrics: Bool { preferLocalFileLyrics ?? (lyricsSourceMode == .priority) }
    // 始终是全部源加「播放器自带歌词」的一个排列(不是"只放启用的那几个")——启用/禁用状态单独由
    // lyricsSources 记录,顺序调整只在这个数组内部交换位置,两者互不干扰,不需要"禁用
    // 一个源时把它从顺序表里摘出来/重新插回去"这种同步逻辑。
    @Published public var lyricsPriorityOrder: [LyricsPriorityEntry] = LyricsPriorityEntry.defaultOrder
    /// lyricsPriorityOrder 里的歌词源,按顺序。
    public var lyricsSourceOrder: [LyricsSource] { lyricsPriorityOrder.compactMap(\.source) }
    // lyrics_sources / lyrics_source_order 里这个版本不认识的名字(更新的版本加的源),写回时原样带上、顺序表里排在末尾。
    // 丢掉的话,装过新版、又装回旧版再写一次盘,那个源就从勾选里没了,新版的迁移标记又已经写过,不会再补勾。见 14 章决策 131。
    private var unknownLyricsSources: [String] = []
    private var unknownLyricsOrder: [String] = []
    // players / launch_lyrimuse_on_players 里这个版本不认识的播放器(更新的版本接的),理由同上。
    private var unknownPlayers: [String] = []
    private var unknownLaunchPlayers: [String] = []
    // 空字符串 = 用默认位置(数据目录的 lyrics/)。用 effectiveLyricsDir
    // 取实际生效的路径,不要直接读这个属性去拼路径。
    @Published public var lyricsDir = ""
    /// 歌词文件夹里逐字歌词的格式,至少一个,第一个是主格式(见 LyricsWordFormat)。全新装机、歌词文件夹还空着时
    /// load() 写成 TTML;老配置缺这个键照旧是 YRC(11 章决策 144)。
    @Published public var lyricsWordFormats: [LyricsWordFormat] = [.yrc]
    /// 动态封面从哪几处找,至少一个(见 MotionCoverSource)。改了用 `toggleMotionCoverSource`。
    @Published public var motionCoverSources: Set<MotionCoverSource> = MotionCoverSource.all
    // 歌词译文的目标语言,详见 LyricsTranslationLanguage 注释。
    @Published public var lyricsTranslationLanguage: LyricsTranslationLanguage = .auto
    /// 本机系统语言,每次 load() 读一遍(见 FeatureFlagsFile.systemLanguage)。「翻译语言包」那一行按它算
    /// 「跟随系统语言」的目标,跟引擎认的是同一个值。
    @Published public private(set) var systemLanguage = ""
    /// 听歌报告的语言,每次 load() 按界面语言算一遍(见 FeatureFlagsFile.reportLanguage)。
    @Published public private(set) var reportLanguage = ""
    // 「跟随播放器启动」:打开勾了的播放器时,引擎顺带唤起 Lyrimuse(lyrimuse-engine/companionlaunch.go,语义见
    // LyrimuseCore.PlayerLinkage 头注)。全新安装为空(不跟随);只有布尔的老配置在 load() 里迁移成列表。
    @Published public var launchLyrimuseOnPlayers: Set<PlaybackPlayer> = []
    /// 见 FeatureFlagsFile.trustedPlayers。改它一律走 trust/untrust 两个方法,别直接赋值
    /// —— 那两个方法负责反查 App 名并立刻落盘(引擎按 mtime 重读,不需要重启)。
    @Published public private(set) var trustedPlayers: [String: String] = [:]
    /// 见 FeatureFlagsFile.playerVariantsOff,原样留着读到的(新版本才认识的 bundle id 写回时不丢)。改它一律走 setPlayerVariant。
    @Published public private(set) var playerVariantsOff: Set<String> = []
    /// 生效的那份(`PlayerVariants.sanitized`),界面上的角标、开关看它。
    public var effectivePlayerVariantsOff: Set<String> { PlayerVariants.sanitized(playerVariantsOff) }
    /// 见 FeatureFlagsFile.lastfmExcludedBundles。改它一律走 updateLastfmExclusion(立刻落盘 + 重启引擎,
    /// 跟 trust/untrust 同一条路 —— 引擎只在启动时读一次这份文件)。
    @Published public private(set) var lastfmExcludedBundles: Set<String> = []
    /// 见 FeatureFlagsFile.listenBrainzExcludedBundles。改它一律走 updateListenBrainzExclusion(立刻落盘,引擎按 mtime 热重读)。
    @Published public private(set) var listenBrainzExcludedBundles: Set<String> = []
    /// 见 FeatureFlagsFile.listenBrainzSubmit / listenBrainzShortTracks / listenBrainzScrobblePoint / listenBrainzWriteMode,
    /// 改完 save(),引擎按 mtime 热重读。
    @Published public var listenBrainzSubmit = true
    @Published public var listenBrainzShortTracks = false
    @Published public var listenBrainzScrobblePoint: LastfmScrobblePoint = .half
    @Published public var listenBrainzWriteMode: LastfmMatchMode = .smart
    /// ListenBrainz「自定义」档的三个维度,同 lastfmMatchArtist / lastfmMatchTrack / lastfmMatchFirstArtistOnly(12 章决策 165)。
    @Published public var listenBrainzMatchArtist = false
    @Published public var listenBrainzMatchTrack = false
    @Published public var listenBrainzMatchFirstArtistOnly = false
    public var listenBrainzTrackRule: LastfmTrackRule {
        get { listenBrainzMatchTrack ? .catalog : .raw }
        set { listenBrainzMatchTrack = newValue == .catalog }
    }
    public var listenBrainzArtistRule: LastfmArtistRule {
        get {
            if listenBrainzMatchArtist { return .catalog }
            return listenBrainzMatchFirstArtistOnly ? .firstOnly : .raw
        }
        set {
            listenBrainzMatchArtist = newValue == .catalog
            listenBrainzMatchFirstArtistOnly = newValue == .firstOnly
        }
    }
    /// 按档位算出的有效值,跟引擎 resolveLBMatch 同一份规则(两侧一起改)。
    public var effectiveListenBrainzMatchArtist: Bool {
        switch listenBrainzWriteMode {
        case .smart: return true
        case .custom: return listenBrainzMatchArtist
        case .raw: return false
        }
    }
    public var effectiveListenBrainzMatchTrack: Bool {
        switch listenBrainzWriteMode {
        case .smart: return true
        case .custom: return listenBrainzMatchTrack
        case .raw: return false
        }
    }
    public var effectiveListenBrainzMatchFirstArtistOnly: Bool {
        listenBrainzWriteMode == .custom && listenBrainzMatchFirstArtistOnly
    }
    /// 见 FeatureFlagsFile.browserPlatformPairs。只经 syncBrowserPlatformPairs 改。
    public private(set) var browserPlatformPairs: [String: [String]]?
    /// 见 FeatureFlagsFile.networkProxy / networkProxyServer。引擎按 mtime 热重读,改了不用重启。
    @Published public var networkProxy: NetworkProxyMode = .auto
    @Published public var networkProxyServer = ""
    /// 见 FeatureFlagsFile.listenSyncAutoLastfmToListenBrainzSince / listenSyncAutoListenBrainzToLastfmSince,0 = 关。改它走
    /// setListenSyncAuto(立刻落盘,引擎按 mtime 热重读)。
    @Published public private(set) var listenSyncAutoLastfmToListenBrainzSince: Int64 = 0
    @Published public private(set) var listenSyncAutoListenBrainzToLastfmSince: Int64 = 0
    /// 见 FeatureFlagsFile.songEntityPhase1。读进来原样写回,界面上不改。
    public private(set) var songEntityPhase1: Bool?
    public var songEntityPhase1Enabled: Bool { songEntityPhase1 ?? true }

    @Published public private(set) var lastError: String?
    /// 上一次保存落盘成功、但引擎没重启——因为用户在「播放器」页主动停用了后台服务(kickstart 对没加载的
    /// job 必然失败)。不是错误:引擎下次启动时读盘就拿到新值。设置窗口底部状态条据此显示一句中性提示
    ///;下一次成功重启清掉。
    @Published public private(set) var pendingUntilServiceEnabled = false
    /// 启动时 features.json 判定为**损坏**(文件在、但不是 JSON 对象,或字段按类型解不出来)的原因;
    /// nil = 正常或文件不存在。非 nil 期间 `persistFile()` 一律拒绝,设置窗口顶部的 `ConfigFileDamageBanner`
    /// 据此显示告示与出口。三态口径见 Core `JSONConfigDocument` 头注。
    @Published public private(set) var loadFailure: String?

    static let fileURL = LyrimusePaths.configFile("lyrimuse-features.json")

    /// 用户排的顺序补全成完整排列:认得的按原顺序保留(去重),没排进去的按 `LyricsPriorityEntry.defaultOrder`
    /// 补在末尾。别在对不上时整体退回默认顺序 —— 那样每加一个新源,「顺序优先」模式下用户手排的顺序就被静默清掉。
    /// 口径同引擎 resolveLyricsSourceOrder。
    static func completedLyricsPriorityOrder(_ order: [LyricsPriorityEntry]) -> [LyricsPriorityEntry] {
        var seen = Set<LyricsPriorityEntry>()
        let kept = order.filter { seen.insert($0).inserted }
        return kept + LyricsPriorityEntry.defaultOrder.filter { !seen.contains($0) }
    }

    /// 「顺序优先」列表此刻显示的各行,按先后:开着的歌词源、「播放器自带歌词」、`pluginIDs` 里的自定义歌词来源
    /// (此刻该出现在表里的那几个,`LyricPluginStore.priorityListIDs`)。还没排进顺序表的自定义歌词来源接在最后。
    func visibleLyricsPriorityEntries(pluginIDs: [String]) -> [LyricsPriorityEntry] {
        Self.completedLyricsPriorityOrder(lyricsPriorityOrder, pluginIDs: pluginIDs)
            .filter { isLyricsPriorityEntryVisible($0, pluginIDs: pluginIDs) }
    }

    func isLyricsPriorityEntryVisible(_ entry: LyricsPriorityEntry, pluginIDs: [String]) -> Bool {
        switch entry {
        case .source(let source): return lyricsSources.contains(source)
        case .playerLocal: return true
        case .plugin(let id): return pluginIDs.contains(id)
        }
    }

    /// 顺序表补上 `pluginIDs` 里还没排进去的自定义歌词来源(接在末尾,先后同引擎,见 `LyricPluginPriority`)。
    static func completedLyricsPriorityOrder(_ order: [LyricsPriorityEntry], pluginIDs: [String]) -> [LyricsPriorityEntry] {
        LyricPluginPriority.appendingMissing(order.map(\.rawValue), sources: pluginIDs.map(LyricPluginSource.sourceName(id:)))
            .compactMap(LyricsPriorityEntry.init(rawValue:))
    }

    /// 把可见列表里的一行挪到第 `to` 位(0 起)。挪之前先把显示着、还没排进表里的自定义歌词来源写进顺序表,位置才记得住;
    /// 不可见的各项原位不动。返回顺序表变没变(变了由调用方 save)。
    func moveLyricsPriorityEntry(_ entry: LyricsPriorityEntry, toVisibleIndex to: Int, pluginIDs: [String]) -> Bool {
        let completed = Self.completedLyricsPriorityOrder(lyricsPriorityOrder, pluginIDs: pluginIDs)
        let visible = completed.filter { isLyricsPriorityEntryVisible($0, pluginIDs: pluginIDs) }
        guard let from = visible.firstIndex(of: entry), visible.indices.contains(to), from != to else { return false }
        lyricsPriorityOrder = ReorderDrag.moved(completed, isVisible: { isLyricsPriorityEntryVisible($0, pluginIDs: pluginIDs) }, from: from, to: to)
        return true
    }

    /// 这台机器上列得出来的翻译来源:端上翻译要 macOS 15,Bergamot 要打包时带了翻译程序。列不出来的各项照样留在
    /// `translationEngines` 里,位置和开关不动。
    static let availableTranslationEngines: Set<TranslationEngine> = {
        var out = Set(TranslationEngine.allCases)
        if #unavailable(macOS 15.0) { out.remove(.apple) }
        if !BergamotModelStore.isAvailable { out.remove(.bergamot) }
        return out
    }()

    /// 「翻译来源」此刻列出的各家:这台机器列得出来的,再按界面语言收起(`TranslationEngineList.listed`)。
    var listedTranslationEngines: Set<TranslationEngine> {
        let chineseUI = UILanguage.isChineseFamilyTag(L10n.current)
        return Self.availableTranslationEngines.filter { engine in
            TranslationEngineList.listed(engine, chineseUI: chineseUI,
                                         on: translationEngines.contains { $0.engine == engine && $0.on },
                                         hasKey: engine.keyService.map { !ConfigStore.shared.translationKey($0).isEmpty } ?? false)
        }
    }

    /// 「翻译来源」列表此刻的各行,按顺序。
    var visibleTranslationEngines: [TranslationEngine] {
        let listed = listedTranslationEngines
        return translationEngines.compactMap(\.engine).filter(listed.contains)
    }

    /// 这一家开着。必须填密钥的还要填了密钥才算,大模型要地址、模型名(发往云端时还有密钥)都填好:没填好时引擎跳过它。
    func isTranslationEngineOn(_ engine: TranslationEngine) -> Bool {
        guard translationEngines.contains(where: { $0.engine == engine && $0.on }) else { return false }
        if engine == .llm { return ConfigStore.shared.translationLLMReady }
        guard engine.needsKey, let service = engine.keyService else { return true }
        return !ConfigStore.shared.translationKey(service).isEmpty
    }

    /// 歌词会去哪儿(`TranslationEngineList.Reach`)。大模型发往本机时算本机。
    var translationReach: TranslationEngineList.Reach {
        let endpoint = ConfigStore.shared.translateLLMEndpoint
        return TranslationEngineList.reach(enabledTranslationEngines, isLocal: { $0.isLocal(llmEndpoint: endpoint) })
    }

    func setTranslationEngine(_ engine: TranslationEngine, on: Bool) {
        translationEngines = TranslationEngineList.setting(translationEngines, engine, on: on)
    }

    /// 「翻译来源」上半截那几行:开着、真能用的,按顺序。引擎依次尝试的就是这几家。
    var enabledTranslationEngines: [TranslationEngine] {
        visibleTranslationEngines.filter(isTranslationEngineOn)
    }

    /// 「未启用的来源」那几格。按固定次序排,不按存着的顺序:开关来回拨时别的格子不跳位。
    var disabledTranslationEngines: [TranslationEngine] {
        TranslationEngineList.disabled(listed: listedTranslationEngines, enabled: enabledTranslationEngines)
    }

    /// 把开着的一行挪到第 `to` 行(0 起),没开的留在存着的原位。返回变没变(变了由调用方 save)。
    func moveTranslationEngine(_ engine: TranslationEngine, toEnabledIndex to: Int) -> Bool {
        let enabled = enabledTranslationEngines
        guard let from = enabled.firstIndex(of: engine), enabled.indices.contains(to), from != to else { return false }
        translationEngines = TranslationEngineList.moved(translationEngines, visible: Set(enabled), from: from, to: to)
        return true
    }

    /// 这台机器是不是**头一回**用 lyrimuse。只给"新装的默认值跟老用户不一样"的开关用
    /// (目前是 `lastfmMatchMode`,见它的声明)。
    ///
    /// 为什么非要这么一个东西:想给某个开关换默认值时,"从没设置过"和"显式选了旧默认值"
    /// 在 features.json 里**长得一模一样** —— persistFile() 写的是全量快照,所以用户只要
    /// 动过**任何**一个别的开关,这个键就已经带着旧默认值落了盘。光看键在不在分不出新老,
    /// 只能另找"这台机器以前就在用"的信号。
    ///
    /// 三个信号任一成立就算老机器。取并集是因为它们各有盲区,单独用哪个都会漏:
    ///  ① `np:hasCompletedOnboarding` 存在 —— 跟 `AppSettingsMirror.restoreIfPristine()` 用的是
    ///     同一个键、同一个语义("这台机器有没有自己的偏好")。它被刻意排除在导出/镜像之外,
    ///     所以在真·新机器上一定不存在。盲区:引导没走完就一直用下去的老用户。
    ///  ② features.json 存在 —— 这台机器跑过旧版(这文件只有 Swift 侧会写)。
    ///     盲区:从没动过任何开关的老用户 —— 那时文件压根还没被创建。
    ///  ③ app-settings 镜像存在 —— 带着配置文件夹搬家过来的老用户。他的 ① 一定不成立
    ///     (那个键不进镜像),② 也未必拷了,这一条专门兜他。
    ///
    /// 三条**全都往"老机器"那边倒**,这是刻意的:判错的代价不对称。判成老机器,最坏是
    /// 新用户拿到旧默认值,他在设置里一眼看得见、随手能改;判成新机器却其实是老用户,等于
    /// 背着他改了 scrobble 行为 —— 而 scrobble 落进 Last.fm 之后基本删不掉。同一条
    /// "写侧不可逆、宁可不动"的取舍贯穿这个开关,见 lastfmMatchMode 的声明。
    static var isFreshInstall: Bool {
        if UserDefaults.standard.object(forKey: "np:hasCompletedOnboarding") != nil { return false }
        let fm = FileManager.default
        if fm.fileExists(atPath: fileURL.path) { return false }
        // 看的是启动之前在不在:启动时 AppDelegate 会先写出一份镜像,那之后文件总是在的。
        if AppSettingsMirror.existedBeforeLaunch { return false }
        return true
    }

    private var savedSnapshot = FeatureFlagsFile()
    private var currentSnapshot: FeatureFlagsFile {
        FeatureFlagsFile(
            // 只写 players——player 是纯读的迁移字段(见其注释),这台机器往后不再写它。
            players: (players.map(\.rawValue) + unknownPlayers).sorted(),
            albumPrefetch: albumPrefetch,
            lyricsAutoUpgrade: lyricsAutoUpgrade,
            lyricsSingleFileAlbum: lyricsSingleFileAlbum,
            lyricsSweepGapSecs: lyricsSweepGapSecs,
            lyricsMachineTranslation: lyricsMachineTranslation,
            lyricsTranslationEngines: translationEngines,
            lyricsBergamotTranslation: effectiveBergamotTranslation,
            lyricsTranslationOnDeviceOnly: effectiveTranslationOnDeviceOnly,
            lastfmMirrorScrobble: lastfmMirrorScrobble,
            // 只写新键;两个遗留字段(lastfm_scrobble_artist_mode /
            // lastfm_scrobble_first_artist_only)都是纯读的迁移字段,见它们的注释。
            //
            // 三个布尔落盘的是**按档位算出来的有效值**,不是 UI 上那三个 @Published ——
            // 智能档恒为 true/true/false、原始档恒为全 false。这样盘上永远不会出现
            // 「mode=smart 但 match_artist=false」这种自相矛盾的组合,引擎那边也就
            // 不必再判一次档位优先级(它确实不判,直接读布尔)。
            lastfmMatchMode: lastfmMatchMode.rawValue,
            lastfmMatchArtist: effectiveMatchArtist,
            lastfmMatchTrack: effectiveMatchTrack,
            lastfmMatchFirstArtistOnly: effectiveMatchFirstArtistOnly,
            scrobbleShortTracks: scrobbleShortTracks,
            lastfmScrobblePoint: lastfmScrobblePoint.rawValue,
            weeklyDigest: weeklyDigest, dailyDigest: dailyDigest,
            weeklyDigestSource: weeklyDigestSource.isEmpty ? nil : weeklyDigestSource,
            dailyDigestSource: dailyDigestSource.isEmpty ? nil : dailyDigestSource,
            monthlyDigest: monthlyDigest, yearlyDigest: yearlyDigest,
            monthlyDigestSource: monthlyDigestSource.isEmpty ? nil : monthlyDigestSource,
            yearlyDigestSource: yearlyDigestSource.isEmpty ? nil : yearlyDigestSource,
            digestTopN: DigestTopN.resolved(digestTopN),
            digestPushTime: DigestPushTime.clockText(digestPushMinutes),
            digestTemplate: DigestTemplateFile(digestTemplate),
            lyricsSources: (lyricsSources.map(\.rawValue) + unknownLyricsSources).sorted(),
            // 只要保存过一次就落这个字段,值如实反映集合状态。它的作用是让上面那条
            // "老配置补 amll"的迁移**只生效一次** —— 之后用户取消勾选才不会被补回来。
            amllLyrics: lyricsSources.contains(.amll),
            // 同上,lyricfind 的迁移标记独立生效一次。
            lyricFindLyrics: lyricsSources.contains(.lyricfind),
            // 同上,kuwo 的迁移标记独立生效一次。
            kuwoLyrics: lyricsSources.contains(.kuwo),
            // 同上,migu 的迁移标记独立生效一次。
            miguLyrics: lyricsSources.contains(.migu),
            // 同上,deezer 的迁移标记独立生效一次。
            deezerLyrics: lyricsSources.contains(.deezer),
            // 同上,applemusic 的迁移标记独立生效一次。不写它,引擎会一直把这个源补回来。
            appleMusicLyrics: lyricsSources.contains(.applemusic),
            // 同上,soda 的迁移标记独立生效一次。不写它,引擎会一直把这个源补回来。
            sodaLyrics: lyricsSources.contains(.soda),
            // 同上,vibe 的迁移标记独立生效一次。
            vibeLyrics: lyricsSources.contains(.vibe),
            // 同上,genie 的迁移标记独立生效一次。
            genieLyrics: lyricsSources.contains(.genie),
            // 同上,petitlyrics 的迁移标记独立生效一次。
            petitLyrics: lyricsSources.contains(.petitlyrics),
            // 同上,zing 的迁移标记独立生效一次。
            zingLyrics: lyricsSources.contains(.zing),
            // 同上,megalobiz 的迁移标记独立生效一次。
            megalobizLyrics: lyricsSources.contains(.megalobiz),
            // 同上,betterlyrics 的迁移标记独立生效一次。
            betterLyricsLyrics: lyricsSources.contains(.betterlyrics),
            // 同上,unison 的迁移标记独立生效一次。
            unisonLyrics: lyricsSources.contains(.unison),
            lyricsSourceMode: lyricsSourceMode.rawValue,
            lyricsSourceOrder: lyricsPriorityOrder.map(\.rawValue) + unknownLyricsOrder,
            preferLocalFileLyrics: preferLocalFileLyrics,
            lyricsAutoWriteback: lyricsAutoWriteback ? true : nil,
            lyricsAutoWritebackOverwrite: lyricsAutoWritebackOverwrite ? true : nil,
            lyricPlugins: lyricPlugins,
            lyricsDir: lyricsDir.isEmpty ? nil : lyricsDir,
            lyricsWordFormats: lyricsWordFormats == [.yrc] ? nil : lyricsWordFormats.map(\.rawValue),
            motionCoverSources: MotionCoverSource.fileValue(motionCoverSources),
            lyricsTranslationLanguage: lyricsTranslationLanguage.rawValue,
            systemLanguage: systemLanguage.isEmpty ? nil : systemLanguage,
            reportLanguage: reportLanguage.isEmpty ? nil : reportLanguage,
            launchLyrimuseOnPlayers: (launchLyrimuseOnPlayers.map(\.rawValue) + unknownLaunchPlayers).sorted(),
            trustedPlayers: trustedPlayers.isEmpty ? nil : trustedPlayers,
            playerVariantsOff: playerVariantsOff.isEmpty ? nil : playerVariantsOff.sorted(),
            lastfmExcludedBundles: lastfmExcludedBundles.isEmpty ? nil : lastfmExcludedBundles.sorted(),
            listenBrainzExcludedBundles: listenBrainzExcludedBundles.isEmpty ? nil : listenBrainzExcludedBundles.sorted(),
            listenBrainzSubmit: listenBrainzSubmit,
            listenBrainzShortTracks: listenBrainzShortTracks,
            listenBrainzScrobblePoint: listenBrainzScrobblePoint.rawValue,
            listenBrainzWriteMode: listenBrainzWriteMode.rawValue,
            listenBrainzMatchArtist: effectiveListenBrainzMatchArtist,
            listenBrainzMatchTrack: effectiveListenBrainzMatchTrack,
            listenBrainzMatchFirstArtistOnly: effectiveListenBrainzMatchFirstArtistOnly,
            songEntityPhase1: songEntityPhase1,
            songEntityShareLyrics: songEntityShareLyrics,
            networkProxy: networkProxy.rawValue,
            networkProxyServer: networkProxyServer.isEmpty ? nil : networkProxyServer,
            listenSyncAutoLastfmToListenBrainzSince: listenSyncAutoLastfmToListenBrainzSince > 0 ? listenSyncAutoLastfmToListenBrainzSince : nil,
            listenSyncAutoListenBrainzToLastfmSince: listenSyncAutoListenBrainzToLastfmSince > 0 ? listenSyncAutoListenBrainzToLastfmSince : nil,
            browserPlatformPairs: browserPlatformPairs
        )
    }

    /// 某个方向的自动同步打开的那一刻(Unix 秒),0 = 关。
    func listenSyncAutoSince(_ direction: ListenSyncDirection) -> Int64 {
        direction == .lastfmToListenBrainz ? listenSyncAutoLastfmToListenBrainzSince : listenSyncAutoListenBrainzToLastfmSince
    }

    /// 打开(记下此刻)或关掉某个方向的自动同步,立刻落盘。已经是这个状态就不动(打开的时刻不刷新)。
    @discardableResult
    func setListenSyncAuto(_ direction: ListenSyncDirection, on: Bool, now: Date = Date()) async -> Bool {
        guard (listenSyncAutoSince(direction) > 0) != on else { return true }
        let since: Int64 = on ? Int64(now.timeIntervalSince1970) : 0
        if direction == .lastfmToListenBrainz {
            listenSyncAutoLastfmToListenBrainzSince = since
        } else {
            listenSyncAutoListenBrainzToLastfmSince = since
        }
        return await save()
    }

    /// 把 AppSettings 里的配对关系镜像进 features.json(AppDelegate 订阅着推过来)。跟上次写下的一样就什么都不做,
    /// 所以只有第一次启动和真改了配对时才落盘。
    public func syncBrowserPlatformPairs(_ pairs: [String: Set<String>]) async {
        let next = BrowserPositionProbe.mirroredPairs(pairs)
        guard next != browserPlatformPairs else { return }
        browserPlatformPairs = next
        _ = await save()
    }

    /// 把一个未知播放器加进信任列表。
    ///
    /// 显示名在这里就地反查并一起存下来,不是每次显示时现查:引擎(Go)也要用它当
    /// ListenBrainz 的 media_player 标签,而 Go 那边没有 NSWorkspace 可用 —— 名字必须由
    /// Swift 侧写进共享文件。反查不到就存空串,标签退回 bundle id(总比谎报成
    /// "Apple Music"好,那会让来源统计彻底失真)。
    public func trust(bundleID: String) async {
        let id = bundleID.trimmingCharacters(in: .whitespaces)
        guard !id.isEmpty, trustedPlayers[id] == nil else { return }
        // 内置播放器本来就认,加进来只会让"已信任"列表看起来莫名多几条(引擎侧
        // resolveTrustedPlayers 也会把它们剔掉,这里提前挡住,别让界面先显示后消失)。
        guard PlaybackPlayer.builtin(forBundleID: PlayerBundleAliases.canonical(id)) == nil else { return }
        trustedPlayers[id] = Self.appDisplayName(forBundleID: id) ?? ""
        _ = await save()
    }

    public func untrust(bundleID: String) async {
        guard trustedPlayers.removeValue(forKey: bundleID) != nil else { return }
        _ = await save()
    }

    /// 「Scrobble 的播放器」按播放器开关(「只控制 lastfm 的上送」)。存的是
    /// **排除**集合:缺失 / 空 = 全部上送,跟其余"缺字段 = 沿用现有行为"的键同一口径,新装机、老配置都不会突然
    /// 少记。一次调用可以同时改多个(那排芯片一次交回整组勾选),只落一次盘、只重启一次引擎;没变化就什么
    /// 都不做。
    public func updateLastfmExclusion(scrobbled: [String], excluded: [String]) async {
        var next = lastfmExcludedBundles
        next.subtract(scrobbled)
        next.formUnion(excluded.filter { !$0.isEmpty })
        guard next != lastfmExcludedBundles else { return }
        lastfmExcludedBundles = next
        _ = await save()
    }

    /// ListenBrainz 页「提交收听的播放器」按播放器开关,跟 Last.fm 那份各管各的(12 章决策 129)。存法、一次改多个、没变化不落盘
    /// 同 updateLastfmExclusion。
    public func updateListenBrainzExclusion(submitted: [String], excluded: [String]) async {
        var next = listenBrainzExcludedBundles
        next.subtract(submitted)
        next.formUnion(excluded.filter { !$0.isEmpty })
        guard next != listenBrainzExcludedBundles else { return }
        listenBrainzExcludedBundles = next
        _ = await save()
    }

    /// bundle id → App 的本地化显示名。查不到返回 nil(App 被删了/从没装过)。
    ///
    /// 优先 `CFBundleDisplayName`(本地化名,中文系统上「酷狗音乐」这种)再退
    /// `CFBundleName`,最后退文件名去掉 .app —— 三级都落空才 nil。
    ///
    /// 结果按 bundle id 记 60 秒(查不到的也记):它要走一次 LaunchServices 再读 Info.plist,而设置页几处在 body 里
    /// 逐项调(时间轴偏移下拉的每一项、播放器页的浏览器排序),页面每重算一次就全部重查一遍。
    public static func appDisplayName(forBundleID bundleID: String) -> String? {
        if let hit = displayNameCache[bundleID], Date().timeIntervalSince(hit.at) < 60 { return hit.name }
        let name = lookUpAppDisplayName(bundleID)
        displayNameCache[bundleID] = (name, Date())
        return name
    }

    private static var displayNameCache: [String: (name: String?, at: Date)] = [:]

    private static func lookUpAppDisplayName(_ bundleID: String) -> String? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        if let info = Bundle(url: url)?.infoDictionary {
            for key in ["CFBundleDisplayName", "CFBundleName"] {
                if let name = info[key] as? String,
                   !name.trimmingCharacters(in: .whitespaces).isEmpty {
                    return name
                }
            }
        }
        let base = url.deletingPathExtension().lastPathComponent
        return base.isEmpty ? nil : base
    }

    // 供 EnrichCacheStore("歌词管理"窗口的文件读写)和 Settings 里的"打开歌词文件夹"
    // 按钮共用——两边都必须认同一个文件夹,不能各自兜底出两份不一致的默认路径。
    public var effectiveLyricsDir: URL {
        if !lyricsDir.isEmpty {
            return URL(fileURLWithPath: lyricsDir)
        }
        return LyrimusePaths.configFile("lyrics")
    }
    public var isDirty: Bool { currentSnapshot != savedSnapshot }

    private init() {
        load()
    }

    /// 不读盘、各项停在初值上的一份,只给遥测造「全默认的那一份」用(`telemetryDefaultSettingSnapshot`),别拿它读写设置。
    init(unloaded: Void) {}

    /// 名单里这个版本不认识的名字,去重、保持原顺序。
    static func unknownNames(_ names: [String]?, known: (String) -> Bool) -> [String] {
        var seen = Set<String>()
        return (names ?? []).filter { !known($0) && seen.insert($0).inserted }
    }

    /// 磁盘上存在、但**这个版本**的 FeatureFlagsFile 不认识的键,原样留着,写盘时再合并回去
    /// —— 否则多设备同步时(如 Mac A 已更新到新版、Mac B 还没跟上,B 写盘时按旧版 struct
    /// 重新编码)会把新版才有的字段丢掉,再同步回去就连累了另一台机器。
    ///
    /// 两个 Store 统一走 Core `JSONConfigDocument`:磁盘上那份对象(全部键,含不认识的)的镜像
    /// 就是 `document.raw`,写盘时 `save(fields:knownKeys:)` 按「已知键以本次编码为准、其余原样保留」合并 ——
    /// 上面说的那条保护由它兑现。同时带来三态(不存在 / 正常 / 损坏),损坏时拒绝保存,见 loadFailure。
    private var document = JSONConfigDocument(url: FeatureSettingsStore.fileURL)

    /// 诊断导出用:磁盘上那份文件的三态。
    public var fileState: JSONConfigDocument.LoadState { document.state }

    public func load() {
        document = JSONConfigDocument.load(url: Self.fileURL)
        loadFailure = nil
        systemLanguage = SystemLanguage.current()
        reportLanguage = ReportLanguage.featuresValue
        var decoded: FeatureFlagsFile?
        switch document.state {
        case .missing:
            break
        case .corrupt(let reason):
            loadFailure = reason
            logger.error("features.json is unusable, saves refused until it is fixed or discarded: \(reason, privacy: .public)")
        case .loaded:
            // 对象再按类型解一遍。对象是合法 JSON 但字段类型对不上(手改成 "album_prefetch": "yes")同样按
            // 损坏处理:退默认值再保存会把整份开关覆盖成默认,跟 JSON 语法坏了没有区别 —— 所以一样拒绝
            // 保存,原因(键名 + 期望类型,不含值)进横幅让用户自己修或放弃。
            do {
                decoded = try JSONDecoder().decode(FeatureFlagsFile.self, from: JSONConfigDocument.serialize(document.raw))
            } catch {
                let reason = "fields do not decode: \(Self.describeDecodingError(error))"
                document.markCorrupt(reason: reason)
                loadFailure = reason
                logger.error("features.json fields do not decode, saves refused: \(reason, privacy: .public)")
            }
        }
        guard let f = decoded else {
            // 文件不存在:各属性停在初值上,整份写出去 —— 引擎只认文件。全新装机先把「上送的写法」抬成
            // 「智能」:只能在这里判(要看 UserDefaults,见 isFreshInstall),也只能在这条路径上判 —— 走到
            // `decoded != nil` 说明文件在、能解析,这台机器必是老的。
            // 文件损坏:维持初值、不写(persistFile 也会拒绝),等用户在横幅里修或放弃。
            if case .missing = document.state {
                if Self.isFreshInstall {
                    lastfmMatchMode = .smart
                    // 文件夹里已有歌词文件(配置删了、数据还在)就不换:换主格式会把它们整份改写。
                    if LyricsBackupStore.hasNoLyricsFiles(in: effectiveLyricsDir) { lyricsWordFormats = [.ttml] }
                }
                writeBack(reason: "missing")
            }
            savedSnapshot = currentSnapshot
            return
        }
        // 这个版本不认识的键留在 document.raw 里,写盘时由 JSONConfigDocument 合并回去(见 document 的注释)。
        let unknownCount = document.raw.keys.filter { !FeatureFlagsFile.knownFileKeys.contains($0) }.count
        if unknownCount > 0 {
            logger.notice("features.json carries \(unknownCount) key(s) this build doesn't know; they will be preserved on write")
        }
        // players 缺失/空数组时退回 player(遗留单选字段)做一次性迁移;两者都没有
        // 可用值才最终兜底 {auto}。迁移结果在本函数末尾随整份写回落盘。
        let decodedPlayers = Set((f.players ?? []).compactMap(PlaybackPlayer.init(rawValue:)))
        unknownPlayers = Self.unknownNames(f.players) { PlaybackPlayer(rawValue: $0) != nil }
        unknownLaunchPlayers = Self.unknownNames(f.launchLyrimuseOnPlayers) { PlaybackPlayer(rawValue: $0) != nil }
        if !decodedPlayers.isEmpty {
            players = decodedPlayers
        } else if let legacy = f.player.flatMap(PlaybackPlayer.init(rawValue:)) {
            players = [legacy]
        } else {
            players = [.auto]
        }
        albumPrefetch = f.albumPrefetch ?? true
        lyricsAutoUpgrade = f.lyricsAutoUpgrade ?? true
        lyricsSingleFileAlbum = f.lyricsSingleFileAlbum ?? false
        // 不在可选档里的值(手改过文件、老版本)按缺省档,同引擎 resolveLyricsSweepGap。
        lyricsSweepGapSecs = f.lyricsSweepGapSecs.flatMap { Self.lyricsSweepGapChoices.contains($0) ? $0 : nil }
            ?? Self.lyricsSweepGapDefault
        lyricsMachineTranslation = f.lyricsMachineTranslation ?? false
        translationEngines = f.lyricsTranslationEngines.map(TranslationEngineList.completed)
            ?? TranslationEngineList.migrated(bergamot: f.lyricsBergamotTranslation, onDeviceOnly: f.lyricsTranslationOnDeviceOnly,
                                              service: f.lyricsTranslationService)
        lastfmMirrorScrobble = f.lastfmMirrorScrobble ?? false
        // 上送匹配:新键缺失/非法时顺着**两级遗留链**迁移(lastfm_match_mode →
        // lastfm_scrobble_artist_mode → lastfm_scrobble_first_artist_only),全都没有才
        // 兜底「原始」。
        //
        // 迁移表的承诺是**行为逐字不变**:旧 smart → 智能、旧 all → 原始、
        // 旧 first → 自定义且只开「合唱只发第一位」(到 照旧不打网络)。
        if let mode = f.lastfmMatchMode.flatMap(LastfmMatchMode.init(rawValue:)) {
            lastfmMatchMode = mode
            lastfmMatchArtist = f.lastfmMatchArtist ?? false
            lastfmMatchTrack = f.lastfmMatchTrack ?? false
            lastfmMatchFirstArtistOnly = f.lastfmMatchFirstArtistOnly ?? false
        } else {
            let legacyFirstOnly = f.lastfmScrobbleArtistMode == "first"
                || (f.lastfmScrobbleArtistMode == nil && (f.lastfmScrobbleFirstArtistOnly ?? false))
            switch f.lastfmScrobbleArtistMode {
            case "smart": lastfmMatchMode = .smart
            default: lastfmMatchMode = legacyFirstOnly ? .custom : .raw
            }
            lastfmMatchArtist = false
            lastfmMatchTrack = false
            lastfmMatchFirstArtistOnly = legacyFirstOnly
        }
        scrobbleShortTracks = f.scrobbleShortTracks ?? false
        // 缺失/非法一律官方规则。
        lastfmScrobblePoint = f.lastfmScrobblePoint.flatMap(LastfmScrobblePoint.init(rawValue:)) ?? .half
        weeklyDigest = f.weeklyDigest ?? false
        dailyDigest = f.dailyDigest ?? false
        weeklyDigestSource = f.weeklyDigestSource ?? ""
        dailyDigestSource = f.dailyDigestSource ?? ""
        monthlyDigest = f.monthlyDigest ?? false
        yearlyDigest = f.yearlyDigest ?? false
        monthlyDigestSource = f.monthlyDigestSource ?? ""
        yearlyDigestSource = f.yearlyDigestSource ?? ""
        digestTopN = DigestTopN.resolved(f.digestTopN)
        digestPushMinutes = DigestPushTime.resolved(f.digestPushTime)
        digestTemplate = DigestTemplate.resolved(title: f.digestTemplate?.title, body: f.digestTemplate?.body)
        // 缺失/空数组(旧配置文件没这个字段,或者曾经被清空过)都按"全部启用"处理。
        // 已下线的源名先剔掉(RetiredLyricsSources):它们不是「更新的版本加的源」,不能当未知名字原样写回。
        let storedSources = RetiredLyricsSources.dropping(f.lyricsSources)
        let storedOrder = RetiredLyricsSources.dropping(f.lyricsSourceOrder)
        let decodedSources = (storedSources ?? []).compactMap(LyricsSource.init(rawValue:))
        unknownLyricsSources = Self.unknownNames(storedSources) { LyricsSource(rawValue: $0) != nil }
        unknownLyricsOrder = Self.unknownNames(storedOrder) { LyricsPriorityEntry(rawValue: $0) != nil }
        var enabled = Set(decodedSources)
        if enabled.isEmpty {
            enabled = Set(LyricsSource.allCases)
        } else {
            // amll/lyricfind/kuwo 的迁移标记各自独立判断——一份配置可能在 amll 时代之后、
            // lyricfind 时代之前保存过(amllLyrics 非空、lyricFindLyrics 为空),这种配置
            // 只该补 lyricfind,不该把 amll 也重新补一遍(用户可能已经手动关掉了它)。
            //
            // 漏掉这一支会让 lyricfind 在已经保存过设置的老用户
            // 机器上静默不参与检索(lyrics_sources 白名单里没有它、
            // lyricFindLyrics 又缺失,本该判定"这是老配置、要补齐"却没有对应分支)。
            if f.amllLyrics == nil {
                // 老配置(写的时候还没有这个源)——见 FeatureFlagsFile.amllLyrics。只补这一次。
                enabled.insert(.amll)
            }
            if f.lyricFindLyrics == nil {
                // 同上,见 FeatureFlagsFile.lyricFindLyrics。
                enabled.insert(.lyricfind)
            }
            if f.kuwoLyrics == nil {
                // 同上,见 FeatureFlagsFile.kuwoLyrics。
                enabled.insert(.kuwo)
            }
            if f.miguLyrics == nil {
                // 同上,见 FeatureFlagsFile.miguLyrics。
                enabled.insert(.migu)
            }
            if f.deezerLyrics == nil {
                // 同上,见 FeatureFlagsFile.deezerLyrics。
                enabled.insert(.deezer)
            }
            if f.appleMusicLyrics == nil {
                // 同上,见 FeatureFlagsFile.appleMusicLyrics。
                enabled.insert(.applemusic)
            }
            if f.sodaLyrics == nil {
                // 同上,见 FeatureFlagsFile.sodaLyrics。
                enabled.insert(.soda)
            }
            if f.vibeLyrics == nil {
                // 同上,见 FeatureFlagsFile.vibeLyrics。
                enabled.insert(.vibe)
            }
            if f.genieLyrics == nil {
                // 同上,见 FeatureFlagsFile.genieLyrics。
                enabled.insert(.genie)
            }
            if f.petitLyrics == nil {
                // 同上,见 FeatureFlagsFile.petitLyrics。
                enabled.insert(.petitlyrics)
            }
            if f.zingLyrics == nil {
                // 同上,见 FeatureFlagsFile.zingLyrics。
                enabled.insert(.zing)
            }
            if f.megalobizLyrics == nil {
                // 同上,见 FeatureFlagsFile.megalobizLyrics。
                enabled.insert(.megalobiz)
            }
            if f.betterLyricsLyrics == nil {
                // 同上,见 FeatureFlagsFile.betterLyricsLyrics。
                enabled.insert(.betterlyrics)
            }
            if f.unisonLyrics == nil {
                // 同上,见 FeatureFlagsFile.unisonLyrics。
                enabled.insert(.unison)
            }
        }
        lyricsSources = enabled
        lyricsSourceMode = f.lyricsSourceMode.flatMap(LyricsSourceMode.init(rawValue:)) ?? .smart
        preferLocalFileLyrics = f.preferLocalFileLyrics
        lyricsAutoWriteback = f.lyricsAutoWriteback ?? false
        lyricsAutoWritebackOverwrite = f.lyricsAutoWritebackOverwrite ?? false
        lyricPlugins = f.lyricPlugins
        // 顺序表跟全部源对不上(刚加了新源、旧文件的顺序表还没有它;文件被手改过)时,用户排过的那几位原样保留,
        // 缺的按默认顺序补在末尾(见 completedLyricsPriorityOrder),补完随整份写回。
        lyricsPriorityOrder = Self.completedLyricsPriorityOrder(
            (storedOrder ?? []).compactMap(LyricsPriorityEntry.init(rawValue:)))
        // 信任名单、排除名单里的播放器别名换成本体的。原件存不下就这次不换,照旧值用。
        let storedBundles = [Array((f.trustedPlayers ?? [:]).keys), f.lastfmExcludedBundles ?? [],
                             f.listenBrainzExcludedBundles ?? []].joined()
        let migratesAliases = PlayerAliasMigration.containsAlias(storedBundles)
            && PlayerAliasMigration.backUpFeatures(document.url, dataDir: document.url.deletingLastPathComponent())
        // 信任列表里后来成了内置播放器的(KKBOX)挪进播放器选择,见 TrustedPlayers.promotingBuiltins。
        let promoted = migratesAliases
            ? PlayerAliasMigration.trusted(f.trustedPlayers ?? [:], players: players)
            : TrustedPlayers.promotingBuiltins(trusted: f.trustedPlayers ?? [:], players: players)
        trustedPlayers = promoted.trusted
        players = promoted.players
        playerVariantsOff = Set((f.playerVariantsOff ?? [])
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        PlayerVariants.note(playerVariantsOff)
        lastfmExcludedBundles = Set((f.lastfmExcludedBundles ?? [])
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        listenBrainzExcludedBundles = Set((f.listenBrainzExcludedBundles ?? [])
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        if migratesAliases {
            lastfmExcludedBundles = PlayerAliasMigration.exclusions(lastfmExcludedBundles)
            listenBrainzExcludedBundles = PlayerAliasMigration.exclusions(listenBrainzExcludedBundles)
        }
        listenBrainzSubmit = f.listenBrainzSubmit ?? true
        listenBrainzShortTracks = f.listenBrainzShortTracks ?? false
        listenBrainzScrobblePoint = f.listenBrainzScrobblePoint.flatMap(LastfmScrobblePoint.init(rawValue:)) ?? .half
        // 旧值 "match" 迁成「自定义、歌名歌手都匹配条目」,随整份写回落盘(12 章决策 165)。
        if f.listenBrainzWriteMode == "match" {
            listenBrainzWriteMode = .custom
            listenBrainzMatchArtist = true
            listenBrainzMatchTrack = true
            listenBrainzMatchFirstArtistOnly = false
        } else {
            listenBrainzWriteMode = f.listenBrainzWriteMode.flatMap(LastfmMatchMode.init(rawValue:)) ?? .smart
            listenBrainzMatchArtist = f.listenBrainzMatchArtist ?? false
            listenBrainzMatchTrack = f.listenBrainzMatchTrack ?? false
            listenBrainzMatchFirstArtistOnly = f.listenBrainzMatchFirstArtistOnly ?? false
        }
        browserPlatformPairs = f.browserPlatformPairs
        songEntityPhase1 = f.songEntityPhase1
        EnrichCacheReader.borrowsEntityLinks = songEntityPhase1Enabled
        EnrichCacheReader.inheritsEntityOffsets = songEntityPhase1Enabled
        // 缺失 = 开,跟引擎 features.go 的默认值一致(18 章决策 49)。
        songEntityShareLyrics = f.songEntityShareLyrics ?? true
        EnrichCacheReader.sharesEntityLyrics = songEntityShareLyrics
        networkProxy = f.networkProxy.flatMap(NetworkProxyMode.init(rawValue:)) ?? .auto
        networkProxyServer = f.networkProxyServer ?? ""
        listenSyncAutoLastfmToListenBrainzSince = max(f.listenSyncAutoLastfmToListenBrainzSince ?? 0, 0)
        listenSyncAutoListenBrainzToLastfmSince = max(f.listenSyncAutoListenBrainzToLastfmSince ?? 0, 0)
        lyricsDir = f.lyricsDir ?? ""
        lyricsWordFormats = LyricsWordFormat.resolve(f.lyricsWordFormats)
        motionCoverSources = MotionCoverSource.resolve(f.motionCoverSources)
        lyricsTranslationLanguage = f.lyricsTranslationLanguage.flatMap(LyricsTranslationLanguage.init(rawValue:)) ?? .auto
        if let raw = f.launchLyrimuseOnPlayers {
            launchLyrimuseOnPlayers = Set(raw.compactMap(PlaybackPlayer.init(rawValue:)))
        } else {
            // 布尔年代的一次性迁移:true(默认)→ 当时的全部候选(选中集合的具体播放器,auto 时五个全上),
            // 这正是引擎当年盯的范围;false → 空。迁移结果随整份写回,布尔键随之删掉。
            launchLyrimuseOnPlayers = PlayerLinkage.migratedLaunchSet(
                legacyEnabled: f.launchLyrimuseOnMusicOpen ?? true, selectedPlayers: players, requiresSole: false)
        }
        // 文件里缺项、还有旧写法、或者系统语言变了:当场整份写回(跟盘上一致就不写)。
        if currentSnapshot != f { writeBack(reason: Self.changedKeys(from: f, to: currentSnapshot).sorted().joined(separator: ",")) }
        savedSnapshot = currentSnapshot
    }

    /// 「清除所有设置」到重启之前不再写 features.json(`persistFile` 直接返回)。只进不出:这个进程接下来就退出。
    private(set) var writesSuspendedForReset = false

    func suspendWritesForReset() { writesSuspendedForReset = true }

    /// load() 把整份当前值写回文件:引擎只认文件,缺项、旧写法、系统语言都靠这一次落盘。不走 save():那条路是
    /// 给用户改设置用的,带着设置窗口状态条的提示。写失败只记日志,下一次保存照样写全。
    private func writeBack(reason: String) {
        do {
            try persistFile()
            logger.notice("features.json rewritten on load: \(reason, privacy: .public)")
        } catch {
            logger.error("rewriting features.json on load failed: \(String(describing: error), privacy: .public)")
        }
    }

    // 只写盘,不重启。
    //
    // 原注释说"底部保存栏会把这个和 ConfigStore.persistFile() 一起调用后统一重启
    // 一次" —— 那个保存栏已经不存在了,且本方法只被自己的 save 调用(
    // 核实)。"只重启一次"现在由 EngineRestartCoordinator 保证。
    public func persistFile() throws {
        // 「清除所有设置」删了文件、马上重启:这期间内存里还是旧值,写下去等于把刚清掉的整份写回来。
        guard !writesSuspendedForReset else { return }
        // 当前快照编码成字典。JSONEncoder 这一步只会因为编程错误失败,不会因为用户数据失败。
        let encoded = try JSONEncoder().encode(currentSnapshot)
        guard let fields = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
            throw ConfigFileSaveError.notSerializable
        }
        do {
            // 已知键以本次编码为准(遗留的 player / lastfm_scrobble_first_artist_only 没编码就从文件删掉,
            // 「这台机器往后不再写它」的语义靠这条),这个版本不认识的键原样保留;写成功后镜像才更新。
            // 磁盘上那份判定为损坏时这里直接抛,一个字节不碰。按 0600 写:手动代理地址可以带账号密码
            // (`user:pass@host:port`,引擎照用),普通权限同机别的账号读得到。
            try document.save(fields: fields, knownKeys: FeatureFlagsFile.knownFileKeys, secure: true)
        } catch JSONConfigDocument.Failure.refusedCorruptFile {
            throw ConfigFileSaveError.refusedCorruptFile
        } catch JSONConfigDocument.Failure.notSerializable {
            throw ConfigFileSaveError.notSerializable
        }
    }

    /// `debug/feature`:把 features.json 里的一个键改成给的 JSON 值(`null` = 删掉、回默认)再当场重读,引擎按改动时间热重读。
    /// 只认这个版本认识的键;改完整份要能解回开关表,不然一个字节不写。文件损坏时同样拒绝。
    @discardableResult
    func debugSetFileValue(key: String, json: String) -> Bool {
        guard FeatureFlagsFile.knownFileKeys.contains(key), loadFailure == nil, !writesSuspendedForReset,
              let value = try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed),
              let encoded = try? JSONEncoder().encode(currentSnapshot),
              var fields = (try? JSONSerialization.jsonObject(with: encoded)) as? [String: Any]
        else { return false }
        if value is NSNull { fields.removeValue(forKey: key) } else { fields[key] = value }
        guard let data = SafeSerialization.jsonData(fields),
              (try? JSONDecoder().decode(FeatureFlagsFile.self, from: data)) != nil,
              (try? document.save(fields: fields, knownKeys: FeatureFlagsFile.knownFileKeys, secure: true)) != nil
        else { return false }
        load()
        return true
    }

    /// 横幅上的「放弃坏文件并重建」:把损坏的 features.json 挪到旁边(`lyrimuse-features.json.corrupt-<时间>`,
    /// 不删),然后用当前内存里的值(损坏时是各开关的默认值)重建并保存。
    @discardableResult
    public func discardCorruptFileAndSave() async -> Bool {
        do {
            if let moved = try document.quarantineCorruptFile() {
                logger.notice("corrupt features.json moved aside as \(moved.lastPathComponent, privacy: .public)")
            }
        } catch {
            lastError = String(format: L10n.t("无法移动损坏的配置文件：%@"), error.localizedDescription)
            logger.error("quarantine failed: \(String(describing: error), privacy: .public)")
            return false
        }
        loadFailure = nil
        return await save()
    }

    /// DecodingError → 「键路径: 期望什么、遇到什么」一句话,不带值。别的错误退回 String(describing:)。
    private static func describeDecodingError(_ error: Error) -> String {
        guard let decoding = error as? DecodingError else { return String(describing: error) }
        let context: DecodingError.Context
        switch decoding {
        case .typeMismatch(_, let c), .valueNotFound(_, let c), .keyNotFound(_, let c), .dataCorrupted(let c):
            context = c
        @unknown default:
            return String(describing: error)
        }
        let path = context.codingPath.map(\.stringValue).joined(separator: ".")
        return path.isEmpty ? context.debugDescription : "\(path): \(context.debugDescription)"
    }

    /// 界面语言换了:报告语言跟着改,马上写盘(引擎热重读,下一份报告就换语言)。没变不写。
    public func followReportLanguage() {
        let next = ReportLanguage.featuresValue
        guard next != reportLanguage else { return }
        reportLanguage = next
        do {
            try persistFile()
            commitSnapshot()
        } catch {
            logger.error("writing report_language failed: \(String(describing: error), privacy: .public)")
        }
    }

    public func commitSnapshot() {
        savedSnapshot = currentSnapshot
    }

    /// 设置窗口底部状态条的「关闭」:清掉上一次保存的失败原因 / 「服务已停用」提示。不改任何数据。
    public func clearApplyStatus() {
        lastError = nil
        pendingUntilServiceEnabled = false
    }

    /// 这次保存改了哪些顶层键(json 键名)。拿它问 `EngineRestartPolicy` 要不要重启引擎。
    /// 编码失败(只会是编程错误)时返回空集合 —— 空集合按"不知道改了什么"处理,照旧重启。
    private var changedFileKeysSinceLastSave: Set<String> {
        Self.changedKeys(from: savedSnapshot, to: currentSnapshot)
    }

    /// 两份快照之间哪些顶层键(json 键名)不一样。编码失败(只会是编程错误)时返回空集合。
    static func changedKeys(from old: FeatureFlagsFile, to new: FeatureFlagsFile) -> Set<String> {
        func fields(_ snapshot: FeatureFlagsFile) -> [String: Any] {
            guard let data = try? JSONEncoder().encode(snapshot),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return [:] }
            return dict
        }
        return EngineRestartPolicy.changedKeys(from: fields(old), to: fields(new))
    }

    // 独立保存入口(持久化+重启+提交快照一步到位)——给本文件里每一个即时保存的开关用。重启去抖在共享的
    // EngineRestartCoordinator 里:私有的一份看不见 ConfigStore 也在重启,"改一个凭据 + 改一个开关"照样两次
    // 重启。别在这里重新加一份局部去抖。
    @discardableResult
    public func save() async -> Bool {
        // 在 persistFile() **之前**算:那一步之后 savedSnapshot 还没动,但先算出来更不容易漏。
        let changedKeys = changedFileKeysSinceLastSave
        do {
            try persistFile()
        } catch ConfigFileSaveError.refusedCorruptFile {
            // 不是「写失败」,是刻意不写:文案直说原因,横幅里有出口。
            lastError = ConfigFileSaveError.refusedCorruptFile.errorDescription
            logger.notice("save refused: features.json on disk is corrupt")
            return false
        } catch {
            lastError = String(format: L10n.t("写入功能开关文件失败：%@"), error.localizedDescription)
            logger.error("write failed: \(String(describing: error), privacy: .public)")
            return false
        }
        // 不重启引擎:它按 mtime 自己热重读这份文件(featuresreload.go),lyrics_dir 也在运行中
        // 切换(lyricsdirswitch.go)。见 EngineRestartPolicy 头注。
        logger.notice("saved, engine hot-reloads it (\(changedKeys.sorted().joined(separator: ","), privacy: .public))")
        lastError = nil
        // 后台服务被用户停用时,文件已是新值、下次启用读盘生效;状态条据此提示「服务已停用」。
        // 看的是开关、不问 launchctl:每次保存(每拨一个开关、退出时的兜底保存)都会走到这里,
        // `EngineServiceManager.isRunning` 会在主线程同步起一个子进程等它退出;而状态条本来也只在
        // 开关关着时才显示这条提示(EngineApplyStatusBar)。
        pendingUntilServiceEnabled = !AppSettings.shared.engineServiceEnabled
        commitSnapshot()
        return true
    }

}

/// features.json 的 `digest_template`。两段都没自定义时整个不写(init 返回 nil),只自定义了一段时另一段不写。
struct DigestTemplateFile: Codable, Equatable {
    var title: String?
    var body: String?

    init?(_ t: DigestTemplate) {
        guard t.isCustom else { return nil }
        title = t.title.isEmpty ? nil : t.title
        body = t.body.isEmpty ? nil : t.body
    }
}
