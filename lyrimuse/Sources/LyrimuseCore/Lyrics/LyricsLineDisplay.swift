import Foundation
import LyrimuseCoreBase

/// 「这一行歌词位现在该显示什么」——歌词展示面共用的那条判定链。
///
/// 抽出来的理由是**顺序**。这条链里有三处"必须排在谁前面"的硬约束,在
/// LyricsOverlayView / NotchLyricsView / LyricsWindowView 三处的注释里各写了一遍:
///   * 「广告中」「纯音乐」要排在「搜索歌词中…」**前面** —— 这两种情况本来就不会有词,
///     落到"搜索中"就会一直转圈;
///   * 「暂无歌词」要排在「网络连接失败」和「搜索歌词中…」**前面** —— 搜完了确实没有,
///     不是网断了、也不是还没搜到;
///   * 「网络连接失败」要排在「搜索歌词中…」**前面** —— 搜不动是因为网断了;
///   * 「歌词引擎未运行」要排在「网络连接失败」和「搜索歌词中…」**前面**、「暂无歌词」**后面** —— 引擎不在就没人去搜,
///     断网标记是引擎写的、它不在时可能是陈旧的;缓存里已有的结论照旧作数。只在在放、没有歌词内容时报(见 15 章决策 115)。
///
/// 顺序错了不编译报错、不崩、不报警,只会长期显示一句**似是而非**的状态(比如一首纯音乐
/// 永远停在"搜索歌词中…")。所以它值得被 selftest 钉住,而不是靠每个 View 各自誊一遍。
///
/// 加菜单栏面板那一行歌词时抽的:那是第四个要走同一条链的地方,再誊一遍就是
/// 四份。另外三处暂时还是各自的内联版本(它们各有描边/阴影/配色的包装),要收敛得另开一刀。
public enum LyricsLineDisplay: Equatable, Sendable {
    /// 有逐字时间轴 —— 调用方按 words 做卡拉OK填色。
    case words
    /// 只有整行文本(行级 LRC,没有逐字数据)。
    case plain
    case adBreak
    /// 电台口白 / 台卡:这一刻在放的不是歌。语义与 adBreak 平行,顺序也挨着它。
    case radioTalk
    case instrumental
    case noLyrics
    case engineNotRunning
    case networkDown
    case searching
    /// 没在放 / 这一刻确实没什么可显示的(间奏、还没开始)。
    case idle

    /// 入参全部是"事实"布尔量,由各个 View 从 PlaybackCoordinator 读;这里只排顺序。
    public static func resolve(
        hasWordTiming: Bool,
        hasCurrentLine: Bool,
        isAdBreak: Bool,
        isRadioTalk: Bool,
        isInstrumental: Bool,
        hasNoLyrics: Bool,
        engineNotRunning: Bool,
        networkDown: Bool,
        hasLyricsContent: Bool,
        isPlaying: Bool
    ) -> LyricsLineDisplay {
        // 有词就直接唱 —— 排在所有状态之前,跟另外三处一致。
        if hasWordTiming { return .words }
        if isAdBreak { return .adBreak }
        // 电台口白 / 台卡:跟广告同一个理由必须排在 searching 之前 —— 那段元数据还停在上一首(口白)
        // 或者压根不是歌(台卡),歌词永远不会有下文,不拦就一直显示「搜索歌词中…」。
        // 用户在歌词窗口上报过这个(截图里正是开台那几十秒还在转圈搜)。
        if isRadioTalk { return .radioTalk }
        if isInstrumental { return .instrumental }
        if hasNoLyrics { return .noLyrics }
        if engineNotRunning, isPlaying, !hasLyricsContent { return .engineNotRunning }
        if networkDown, !hasLyricsContent { return .networkDown }
        if isPlaying, !hasLyricsContent { return .searching }
        return hasCurrentLine ? .plain : .idle
    }

    /// 这一档后面接不接「搜索歌词…」。跟歌词窗口空状态那颗(`LyricsWindowEmptyState.offersSearch`)同一条规则:
    /// 只有确定没找到、或断网查不了时给;词只来自文字稿的那一类(播客)搜到了也不显示,不给。
    public func offersSearch(usesTranscript: Bool) -> Bool {
        switch self {
        case .noLyrics, .networkDown: return !usesTranscript
        default: return false
        }
    }

    /// 这一档有没有歌词时间轴可调。广告、口白、纯音乐、暂无歌词没有词,调了看不到效果;正在搜索时算有,换歌那一下不闪。
    public var offersTimelineControls: Bool {
        switch self {
        case .adBreak, .radioTalk, .instrumental, .noLyrics: return false
        default: return true
        }
    }

    /// 同一条规则,只拿决定它的那四项算:灵动岛时间行中间那组、悬浮歌词 ⚙ 菜单和菜单栏右键菜单的「歌词偏移」用。这四种状态下没有句子,
    /// 别的状态都算有,所以不用把整条判定链的入参凑齐。
    public static func offersTimelineControls(isAdBreak: Bool, isRadioTalk: Bool, isInstrumental: Bool, hasNoLyrics: Bool) -> Bool {
        resolve(hasWordTiming: false, hasCurrentLine: false, isAdBreak: isAdBreak, isRadioTalk: isRadioTalk,
                isInstrumental: isInstrumental, hasNoLyrics: hasNoLyrics, engineNotRunning: false, networkDown: false,
                hasLyricsContent: false, isPlaying: true).offersTimelineControls
    }
}
