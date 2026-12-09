import Foundation
import LyrimuseCore

/// 榜单、那年今日、热力图点开那一天的模型:Last.fm(`LastfmStatsService`)和 ListenBrainz(`ListenBrainzStatsService`)共用,
/// 共用展示面和两个详情页的视图都认它们。Last.fm 那边按原名留了 typealias,快照里的键名不变。见 12 章决策 128。

enum ListeningChartKind: String, CaseIterable, Identifiable {
    case artists, albums, tracks
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .artists: return L10n.t("歌手")
        case .albums: return L10n.t("专辑")
        case .tracks: return L10n.t("歌曲")
        }
    }
}

/// 榜单四档。值沿用 Last.fm 的时段名(存在偏好里);档名两边不同:Last.fm 是滚动窗口(`displayName`),
/// ListenBrainz 收听历史汇总建成之前是按 UTC 的自然周、月、年,建成后同 Last.fm(`ListeningStatsSource.chartPeriodName`)。
enum ListeningChartPeriod: String, CaseIterable, Identifiable {
    case week = "7day", month = "1month", year = "12month", overall = "overall"
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .week: return L10n.t("近 7 天")
        case .month: return L10n.t("近 30 天")
        case .year: return L10n.t("近一年")
        case .overall: return L10n.t("全部")
        }
    }

    /// ListenBrainz 收听历史汇总建成之前的档名:自然周、月、年。
    var naturalName: String {
        switch self {
        case .week: return L10n.t("本周")
        case .month: return L10n.t("本月")
        case .year: return L10n.t("今年")
        case .overall: return L10n.t("全部")
        }
    }
}

struct ListeningChartEntry: Identifiable, Equatable, Codable {
    let rank: Int
    let name: String
    /// 专辑/歌曲的所属歌手;歌手榜为空。
    let detail: String
    let playcount: Int
    /// 只有专辑榜有真封面(歌手/歌曲的 image 是 Last.fm 的白星占位图),其余留 nil,
    /// 由 UI 画首字母色块。ListenBrainz 的专辑、歌曲是 Cover Art Archive 的封面。
    let imageURL: URL?
    /// 上一期名次(升降箭头用):0 = 上一期榜里没有,nil = 这一档没有可比的上一期。
    var previousRank: Int? = nil
    /// 歌曲榜、专辑榜:并进这一行的其它写法(见 ChartMerge)。老快照没有这个键,解码为 nil。
    var variants: [ChartRow]? = nil
    /// ListenBrainz 这一行实体的 MBID(歌手 / 专辑组 / 录音),点开去它的页面,没有时按名字去 MusicBrainz 搜;Last.fm 没有。
    var mbid: String? = nil
    /// ListenBrainz 歌手榜:引擎并进这一行的各写法和各自的 MBID(只有一种时 nil),歌手展开按它们归歌;Last.fm 没有。
    var artistNames: [String]? = nil
    var artistMBIDs: [String]? = nil
    var id: Int { rank }

    /// 显示的写法在前、并进来的其它写法在后。封面、右键链接、引擎预取都按写法查,依次试。
    var spellings: [(artist: String, name: String)] {
        [(detail, name)] + (variants ?? []).map { ($0.artist, $0.name) }
    }
}

/// 一档榜单对比的上一期窗口。listens 为 0 = 上一期一条收听都没有:不画箭头,只说明原因。
struct ListeningChartWindow: Equatable, Codable {
    let from: Date
    let to: Date
    let listens: Int
}

/// 「那年今日」的结果。Codable 是为了进快照:它的内容按日历天定义、同一天内不会变,落盘后启动不用再
/// "正在查"1–9 秒(本机链路)。
struct ListeningOnThisDay: Equatable, Codable {
    /// 当天播放最多的一首:曲目本身 + 那天听了几次 + 那天最后一次的时刻。
    struct TopTrack: Equatable, Identifiable, Codable {
        let track: ListeningRecentTrack
        let count: Int
        let lastPlayed: Date?
        var id: String { track.id }
    }
    let yearsAgo: Int
    let total: Int
    /// 当天播放最多的前三首(次数降序),跟副标题讲的"循环最多"同一个口径。
    let top: [TopTrack]
    /// 这份结果覆盖的是那一天还是那一周(当天为空时放宽到 ±3 天,见 OnThisDayPlanner)。
    /// 老快照没有这个字段 → nil → 当作一天。
    var span: OnThisDayPlanner.Span?
    var isWeek: Bool { span == .week }
}

/// 「那年今日」这一轮到底发生了什么:还没取 / 正在取、取到了、那几天确实没听、请求全挂。界面靠它分四种样子画。
enum ListeningOnThisDayOutcome: Equatable { case pending, loaded, empty, failed }

/// 热力图上点开的那一天。
enum ListeningDayListens: Equatable {
    case loading
    case loaded(total: Int, top: [ListeningOnThisDay.TopTrack])
    /// 日桶说那天有收听、服务那一天却一条都没给(删掉的记录、时区边界)。
    case empty
    case failed
}
