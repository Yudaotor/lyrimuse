import Foundation

/// ListenBrainz 页提醒「Last.fm 上更早的收听不在 ListenBrainz 上」的那一条:「建议」分组里的一行,和最近记录空着时的入口,
/// 两处用同一个判据(`evaluate`)。见 12 章决策 178。
public enum ListenBrainzLastfmHistoryHint: String, Equatable, Sendable {
    /// 读不了 Last.fm(没有 Pro):只能从 lastfm.ghan.nl 导出后「从文件导入」。
    case importFile
    /// 读得了 Last.fm:「从 Last.fm 同步」补最近 30 天,更早的仍从文件导入。
    case syncFromLastfm

    /// lastfm.ghan.nl 的导出页:填 Last.fm 用户名,导出 JSON 或 CSV,「从文件导入」认这两种。
    public static let exportPage = URL(string: "https://lastfm.ghan.nl/export/")!
    /// 「建议」里那一条点过「隐藏」。
    public static let dismissedKey = "np:listenBrainzLastfmHistoryHintDismissed"
    /// 「从文件导入」导入过一次(添加了收听,或文件里的都已在 ListenBrainz 上)。
    public static let importedKey = "np:listenBrainzLastfmFileImported"

    /// 两个账号都连着、ListenBrainz 网站没在从 Last.fm 导入(那条路会自己把历史带过去,另有重复提示)、
    /// 没从文件导入过、没隐藏过时才出;读得了 Last.fm 就指「从 Last.fm 同步」,否则指「从文件导入」。
    /// 最近记录空着时的入口传 `dismissed: false`:隐藏的是常驻的那条建议,页面空着时仍给一个去处。
    public static func evaluate(listenBrainzLinked: Bool, lastfmConnected: Bool, lastfmReadable: Bool,
                                websiteImportsLastfm: Bool, imported: Bool, dismissed: Bool) -> Self? {
        guard listenBrainzLinked, lastfmConnected, !websiteImportsLastfm, !imported, !dismissed else { return nil }
        return lastfmReadable ? .syncFromLastfm : .importFile
    }

    /// 入口跳到「规则」段的哪一行(设置搜索条目的标题键)。
    public var rowTitleKey: String {
        switch self {
        case .importFile: return "从文件导入"
        case .syncFromLastfm: return "从 Last.fm 同步"
        }
    }

    /// 「从文件导入」这一次的结果算不算「导入过」:添加了收听,或预览下来文件里的都已在 ListenBrainz 上。
    public static func countsAsImported(_ state: ListenImportRowState) -> Bool {
        switch state {
        case .nothing: return true
        case let .finished(run): return run.accepted > 0
        default: return false
        }
    }
}

/// `debug/listenbrainz-lastfm-history?state=fresh|dismissed|imported`:只在内存里盖掉「隐藏过」「导入过」两个标记,
/// `auto` = 交还(nil)。不写偏好。
public enum ListenBrainzLastfmHistoryPreview: String, CaseIterable, Sendable {
    case fresh
    case dismissed
    case imported

    public var dismissed: Bool { self == .dismissed }
    public var imported: Bool { self == .imported }
}
