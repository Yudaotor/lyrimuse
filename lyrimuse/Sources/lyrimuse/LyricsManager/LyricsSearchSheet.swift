import AppKit
import Combine
import LyrimuseCore
import SwiftUI
import UniformTypeIdentifiers
import os

// "联网搜索候选歌词"弹窗。左边一块浮起来的侧栏:查询词(歌名 / 歌手 / 专辑)、「重新搜索」和搜出来的
// 候选(来源 + 分数 + 是否逐字);右边是选中候选的预览,"采用此候选"把内容交回调用方
// (调用方负责真正写回缓存,这里只管搜索和展示)。onApply 是可等待的、回报有没有真的落盘:
// 面板据此挪「当前使用」徽标、给一条回声,采纳后不关(理由见 apply(_:))。
//
// 宿主只有「搜索歌词…」独立窗口(`LyricsQuickSearchWindow`,各个入口都开它,见 11 章决策 130、131):标题栏透明、内容铺到
// 最顶上,红绿灯落在侧栏顶部那一截里,关窗交给红灯和 Esc。版面与取舍见 11 章决策 51。
//
// 歌名/歌手/专辑是可编辑字段,默认沿用这首歌本身的元数据,也支持改关键词后重新联网
// 查(比如原始元数据不准/有别名,想换个关键词试试能不能搜到更好的候选)。改这三个
// 字段只影响"拿什么关键词去查",不影响写回哪条缓存记录——onApply 只回传选中的
// candidate,真正决定写入 key 的是宿主(`LyricsQuickSearchWindow`)传进来的 `songKey`,
// 跟 artist/title/album 这三个字段无关。
struct LyricsSearchSheet: View {
    // 原始值——用来在用户改乱查询关键词之后一键恢复,也是"默认查询"这句里"默认"的
    // 具体所指(初次打开时 artist/title/album 就是从这三个值来的)。
    let originalArtist: String
    let originalTitle: String
    let originalAlbum: String
    /// 面板为之打开的那一首的缓存 key(跟宿主写回的是同一条)。正在放的就是这首时,预览标出此刻唱到哪一句、能点时间跳过去。
    /// 宿主必须传(contracts 组守卫钉着)。
    let songKey: String
    // 这首歌眼下实际生效的歌词来源(EnrichCacheStore.Summary.lyricsSource,比如"qq")——
    // 默认选中它,而不是"搜索结果里谁先到就选谁":默认选中的
    // 候选应该是眼下正在用的这一份,不是随便哪个候选,不然明明已经在用 QQ 音乐的歌词,
    // 打开这个弹窗却默认高亮着完全不相关的 kugou,容易误导成"当前用的就是这个"。
    let currentSource: String?
    /// 这首歌当前正文的「只取词」指纹(ManualPickLock.fingerprint),nil = 调用方拿不到正文。
    /// 「当前使用」徽标是来源 + 词双判据(LyricsCandidateDuplicates.isCurrent):同源但
    /// 正文被手改过的不再标当前;拿不到指纹时退回只比来源。宿主必须传(contracts 组守卫钉着)。
    let currentFingerprint: String?
    /// 宿主读到的当前那份是不是用户手动选定的(「当前使用」那条挂「手动选定」标签)。
    let currentPick: ManualPickLock.Mark
    /// 曲目真实时长(秒),0 表示未知。必须传:打分里时长匹配那一档权重很重,传 0 时整档对所有候选跳过,面板里的排名
    /// 就跟自动选歌词时用的那组分数对不上。候选的源自报曲长也拿它比(`durationLabel`)。
    let durationSecs: Double

    /// 窗口能拖到的最小内容尺寸。宽:侧栏连外边距约 404pt,右边预览至少留 ~400pt;高:独立小窗里侧栏
    /// 上半截(红绿灯那一截 + 查询卡 + 按钮 + 表头)约 240pt,剩下的放得下三条候选。独立小窗的宿主在面板出来之前也用这一对。
    static let minimumSize = CGSize(width: 800, height: 580)
    /// 窗口第一次开的尺寸(场景的 `.defaultSize`),之后窗口自己记尺寸。宽度要让右边预览栏够 `compareMinWidth`,
    /// 选中别的候选时两栏对照才摆得出来(见 11 章决策 131)。
    static let defaultSize = CGSize(width: 1360, height: 820)
    /// 侧栏宽度,固定、不能拖。
    private static let sidebarWidth: CGFloat = 396
    /// 侧栏离窗口边缘的距离。
    private static let panelInset: CGFloat = 8
    /// 侧栏的圆角。
    private static let panelCornerRadius: CGFloat = 22
    /// 调用方真正写回缓存,回报有没有落盘。面板等它结束再决定:成功 → 挪「当前使用」徽标、给一条回声;
    /// 失败 → 在标题栏说一句,让人直接重试。
    let onApply: (LyricsSearchService.Candidate) async -> ApplyOutcome
    /// 撤销刚才那次采纳:调用方按 undo_id 交引擎放回,回报引擎的结果(失败原因在 errorCode)。
    let onUndo: (String) async -> EnrichEditChannel.Result

    /// 一次采纳的结果:落没落盘,和撤这一笔用的 undo_id(引擎没给时 nil,回声上不出「撤销」)。
    struct ApplyOutcome {
        let saved: Bool
        let undoID: String?
    }
    /// 打开面板时这首歌是不是标成了纯音乐(宿主读缓存给的)。
    let isMarkedInstrumental: Bool
    /// 标 / 撤「纯音乐」:调用方按打开面板时那首歌写回,回报有没有落盘。宿主必须传(contracts 组守卫钉着)。
    let onSetInstrumental: (Bool) async -> Bool
    /// 「重新自动匹配」:请引擎按设置里的「匹配算法」重挑一轮、等结论(宿主转给 LyricsRematchRunner,跟歌词管理那颗
    /// 按钮同一条路),不经过这里的候选列表。参数是进度回调(回过话的源数 / 一共几个源);返回 nil = 没拿到结论。
    /// 宿主必须传(contracts 组守卫钉着)。
    let onAutoMatch: (@escaping (Int, Int) -> Void) async -> AutoMatchOutcome?

    /// 一轮「重新自动匹配」的结果:结论,和撤这一轮用的 undo_id(这一轮没改歌词选择、引擎没给时 nil,结论旁不出「撤销」)。
    struct AutoMatchOutcome {
        let line: LyricsRematch.Line
        let undoID: String?
    }

    /// 正在写回的那条候选的来源(按钮禁用 + 文案变「正在采用…」);nil = 没有在飞的采纳。
    @State private var applyingSource: String?
    /// 本次面板存活期间最后一次采纳成功的来源。「当前使用」徽标认 `appliedSource ?? currentSource`
    /// —— `currentSource` 由宿主给,宿主不跟着刷新时就是打开面板那一刻的快照。换歌时重置;宿主给的
    /// 来源 / 指纹变了也重置,那份比这里记的新(后台重打分换了正文,或者宿主读到了刚采纳的那条)。
    @State private var appliedSource: String?
    /// 跟 appliedSource 配对:刚采纳那条的指纹,「当前使用」双判据的另一半。
    @State private var appliedFingerprint: String?
    /// 跟 appliedSource 配对:刚采纳那条落盘后的手动选定标记。
    @State private var appliedPick: ManualPickLock.Mark = .none
    @State private var applyFeedback: ApplyFeedback?
    @State private var applyFeedbackGeneration = 0
    /// 回声上那颗「撤销」撤的那一笔;回声消失、换歌、关窗、再采纳一次都清掉。
    @State private var pendingUndo: PendingUndo?
    /// 撤销在飞(按钮禁用)。
    @State private var undoing = false
    /// 本次面板存活期间切过的纯音乐标记;nil = 没切过,认宿主给的。换歌、宿主给的值变了都重置。
    @State private var instrumentalOverride: Bool?
    /// 纯音乐标记正在写回(标记按钮禁用)。
    @State private var settingInstrumental = false
    /// 「重新自动匹配」在飞:按钮禁用,标题行下面出进度;采纳、标纯音乐也置灰(期间改了条目,引擎这一轮就作废)。
    @State private var autoMatching = false
    /// 歌词管理那边也可能正在重新匹配(见 LyricsRematchActivity)。
    @ObservedObject private var rematchActivity = LyricsRematchActivity.shared
    @State private var autoMatchDone = 0
    @State private var autoMatchTotal = 0
    /// 上一轮自动匹配的结论,挂在标题行下面;换歌、再点一次、采纳成功时收掉。
    @State private var autoMatchLine: LyricsRematch.Line?

    private struct ApplyFeedback: Equatable {
        let text: String
        let ok: Bool
        /// 这条回声带「撤销」按钮。
        var undoable = false
    }

    /// 采纳(或重新自动匹配)那一笔的 undo_id,和那一笔之前面板上「当前使用」那几样(撤销成功后摆回去,宿主重读缓存后再按缓存校正)。
    private struct PendingUndo {
        var id: String
        /// 撤的是「重新自动匹配」那一轮:「撤销」挂在结论那一行,不在回声上。
        var autoMatch = false
        let appliedSource: String?
        let appliedFingerprint: String?
        let appliedPick: ManualPickLock.Mark
        let instrumentalOverride: Bool?
        let storedCandidate: LyricsSearchService.Candidate?
        let keptCurrentHit: LyricsSearchService.Candidate?
        let importedCandidate: LyricsSearchService.Candidate?
        let selectedSource: String?
    }

    @Environment(\.dismiss) private var dismiss
    // 只为了让这个弹窗在手动切换语言时重新渲染,同 LyricsManagerView 的理由 ——
    // 经 AppLanguageObserver 窄代理,不整对象订阅 AppSettings(那样设置页
    // 拖任何滑杆/色轮都会打醒这个面板的整个 body,含候选列表和预览面板)。
    @ObservedObject private var languageSettings = AppLanguageObserver.shared
    // candidates / isSearching 分开存,不揉成一个「加载中 / 已加载 / 失败」三态:结果是陆续到达的(引擎按 NDJSON 逐行
    // 输出,见 LyricsSearchService.search 的 onUpdate),「还在搜」和「已经有哪些候选」是两个独立维度。
    @State private var candidates: [LyricsSearchService.Candidate] = []
    /// candidates 每换一批加一,`duplicates` 按它缓存(见 DisplaySignatureMemo)。
    @State private var candidatesRevision = 0
    /// 这首歌现在缓存里存着的那一版(`isStored`),打开面板就摆进「当前使用」那一块、先选中它,其他源接着搜;搜到同一份(来源和
    /// 正文都一样)就换成搜到的那条,没搜到(手改过、来源是播放器本地歌词、那个源这次没回)就一直留着。见 currentShown、11 章决策 99、100。
    @State private var storedCandidate: LyricsSearchService.Candidate?
    /// 最近一次在搜索结果里认出的「当前使用」那条(刚采纳的那条也算)。存着的那一版拿不到、或者跟当前使用对不上时,
    /// 重新搜索那一轮那个源没回,「当前使用」靠它留着。换歌时清掉;不再是当前使用时 `currentShown` 不认它。见 11 章决策 194。
    @State private var keptCurrentHit: LyricsSearchService.Candidate?
    /// 这个面板作为搜索发起方的身份,见 `LyricsSearchService.Owner`。
    @State private var searchOwner = LyricsSearchService.Owner()
    /// 预览区那份按行拆好的正文(`LyricsPreviewText.rows` 要整首走一遍播放引擎),而查询词每敲一个字、
    /// 每到一批候选都会重算 body;选中的候选没变就沿用上一次的结果。
    @State private var previewMemo = PreviewRowsMemo()
    /// 当前使用那份的预览行,对照用(`comparison`)。
    @State private var currentPreviewMemo = PreviewRowsMemo()
    @State private var displaySignatures = DisplaySignatureMemo()
    /// 面板所在那扇窗口看不看得见,往下传给预览(`previewHostVisible`):看不见时当前句不跟播放走表。
    @StateObject private var windowSurface = SettingsWindowSurface()
    /// 预览显示原文 / 原文 + 译文 / 原文 + 读音;选中的候选没有那一档时按原文显示,选择本身不改,换到有的候选又回来。
    /// 跟歌词管理详情页记在同一个偏好键,两边改一处另一处跟着变,下次打开照旧。
    @AppStorage(LyricsManagerDisplayMode.defaultsKey) private var displayMode: LyricsManagerDisplayMode = .translation
    /// 预览跟着播放滚到当前句(只在正在放的就是这首时有这颗开关),手动滚一下就暂停;换选一条候选时重新打开。
    @State private var followPlayback = true
    /// 右侧预览这一栏够不够宽并排对照(`compareMinWidth`)。只记跨没跨过这道线,不记宽度本身:拖窗口边框时宽度每帧
    /// 都变,记宽度就是整张面板每帧重算一遍。
    @State private var previewIsWide = false
    /// 对照结果按两边内容缓存(`comparison`)。
    @State private var comparisonMemo = ComparisonMemo()
    @State private var compareCellsMemo = CompareCellsMemo()
    /// 候选列表每一行跟当前使用的对照结论,后台算、按两边内容缓存(`CandidateRowDiffStore`)。用 @State 拿着、面板本身
    /// 不观察它:结果陆续交回时只重算各行的悬停说明(`CandidateRowDiffNote` 自己观察),整张面板不跟着重算。
    @State private var rowDiffs = CandidateRowDiffStore()
    @StateObject private var nowPlaying = LyricsSearchNowPlaying()
    /// 这首在窗口开着期间放过(打开时正在放也算)。换歌后的「正在播放」那一行只在它为 true 时出。
    @State private var playedWhileOpen = false
    /// 查询对象(换歌)换了几次,见 apply 里那道守卫。
    @State private var subjectGeneration = 0
    /// 候选列表有没有焦点:点一行时交给它,方向键才换得了行(onMoveCommand)。每轮搜索列表出来时也交给它(`takeListFocus`)。
    @FocusState private var candidateListFocused: Bool
    /// 这一轮搜索还没把焦点交给候选列表。
    @State private var listFocusPending = false
    /// 这一轮搜索发出时的查询词(歌名、歌手、专辑);之后改过就是用户在输入,不抢输入框的焦点。
    @State private var searchedQuery: [String] = []
    /// 「内容与其他候选相同」「不可用」两个折叠组展开了没有(LyricsCandidateGroups)。选中的那条落在收起的组里时自动展开。
    @State private var showsSameGroup = false
    @State private var showsExcludedGroup = false
    /// 导入的歌词文件做成的那条候选(`importFiles`),摆在侧栏「导入的歌词」那一块。换歌时清掉,采用之后挪进「当前使用」。
    @State private var importedCandidate: LyricsSearchService.Candidate?
    /// 正在解析导入的文件(「导入文件…」按钮禁用)。
    @State private var importing = false
    /// 有文件拖到面板上方(画松手即导入的提示)。
    @State private var importDropTargeted = false

    /// 一条候选在预览里要的东西,按候选内容和设置里开着读音的文字种类算一次。
    private struct PreviewRows {
        let plain: [LyricsPreviewRow]
        /// 带读音的那份(候选自带的,加上按设置现算的,跟采纳后歌词窗口显示的一样);这份歌词里没有能标读音的字时是空的。
        let romanized: [LyricsPreviewRow]
        let hasTranslation: Bool
        let hasRomanization: Bool
        /// 没有读音只是因为设置里没开这种语言(候选自带读音,或者有能标读音的字)。
        let romanizationOffInSettings: Bool
        /// 有没有一行带时间;纯文本候选没有,不画时间列、不标当前句。
        let timed: Bool
        /// 候选自带的 `[offset:]`,算法同 LyricsSyncEngine.load:先看整行歌词,为 0 再看逐字。
        let embeddedOffsetMs: Int
    }

    private final class PreviewRowsMemo {
        private var inputs: [String] = []
        private var cached: PreviewRows?

        func rows(_ c: LyricsSearchService.Candidate, scripts: RomanizationScripts,
                  reading: JapaneseReadingStyle) -> PreviewRows {
            let inputs = [c.lyrics, c.lyricsTr, c.lyricsRoma, c.lyricsRomaGenerated, c.lyricsYRC, c.title, c.artist,
                          String(scripts.rawValue), c.lyricsKana, reading.rawValue, "\(c.songLanguage)"]
            if let cached, inputs == self.inputs { return cached }
            // 当前句逐字染色的字取自这条候选自己的逐字轨(见 11 章决策 101)。
            func withKaraoke(_ rows: [LyricsPreviewRow]) -> [LyricsPreviewRow] {
                LyricsPreviewText.attachingKaraoke(rows, lyrics: c.lyrics, yrc: c.lyricsYRC, title: c.title, artist: c.artist)
            }
            let plain = withKaraoke(
                LyricsPreviewText.rows(lyrics: c.lyrics, yrc: c.lyricsYRC, translation: c.lyricsTr, title: c.title, artist: c.artist))
            // 台语候选没有歌词源的读音时用引擎标的台罗,跟采纳后条目里存的一样。
            let roma = c.lyricsRoma.isEmpty ? c.lyricsRomaGenerated : c.lyricsRoma
            let mayRomanize = !roma.isEmpty
                || LyricsPreviewText.mayHaveRomanization(c.lyrics, scripts: scripts, songLanguage: c.songLanguage)
            let romanized = mayRomanize
                ? withKaraoke(LyricsPreviewText.rows(lyrics: c.lyrics, yrc: c.lyricsYRC, translation: c.lyricsTr, romanization: roma,
                                                     romanizationScripts: scripts, kanaDonor: c.lyricsKana,
                                                     japaneseReading: reading, songLanguage: c.songLanguage,
                                                     title: c.title, artist: c.artist))
                : []
            let hasRomanization = romanized.contains { !($0.romanization ?? "").isEmpty }
            let embedded = LRCParser.parseOffsetMs(c.lyrics)
            let rows = PreviewRows(
                plain: plain, romanized: romanized,
                hasTranslation: plain.contains { !($0.translation ?? "").isEmpty },
                hasRomanization: hasRomanization,
                romanizationOffInSettings: !hasRomanization && (!roma.isEmpty
                    || LyricsPreviewText.mayHaveRomanization(c.lyrics, scripts: .default, songLanguage: c.songLanguage)),
                timed: plain.contains { $0.timeMs != nil },
                embeddedOffsetMs: embedded != 0 ? embedded : LRCParser.parseOffsetMs(c.lyricsYRC))
            self.inputs = inputs
            cached = rows
            return rows
        }
    }
    /// 表头那一行「还在搜索」的进度,一句一件事、用「 · 」连起来:「6 个源已有结果 · 还有 7 个源在搜」,第二轮起
    /// 「第 2 轮：换个写法再搜 · 还有 7 个源在搜」。哪几句、什么时候不写见 `LyricsSearchProgress`;「已有结果」的数跟右边
    /// 徽标的分子是同一个数,徽标就读得懂了。见 11 章决策 185。
    private var searchProgressText: String {
        let responded = Self.allLyricSourceNames.filter(respondedSources.contains).count
        return LyricsSearchProgress.parts(responded: responded, done: sourcesDone, total: sourcesTotal, round: searchRound)
            .map { part in
                switch part {
                case .querying:
                    return L10n.t("正在查询各个歌词源…")
                case let .responded(n):
                    return String(format: L10n.plural("%@ 个源已有结果", count: n), n.formatted())
                case let .retrying(round):
                    return String(format: L10n.t("第 %@ 轮：换个写法再搜"), round.formatted())
                case let .waiting(n):
                    return String(format: L10n.plural("还有 %@ 个源在搜", count: n), n.formatted())
                }
            }
            .joined(separator: " · ")
    }

    // 歌词源的完整名单,直接读 LyricsSource.allCases(FeatureSettingsStore.swift),别在这里手抄一份。Go / Swift 两份名单
    // 逐个相等、这个文件里没有手抄名单、空状态那句的数字等于源数,由 selftest contracts 组「歌词源名单」守卫钉住。
    // 顺序跟设置页「歌词源」列表一致(同一个 enum);开着的自定义来源(plugin:<id>)接在后面,引擎把它们算进联网源、分母里有它们。
    private static var allLyricSourceNames: [String] { LyricsSource.allCases.map(\.rawValue) + activeLyricPluginSourceNames() }

    // 这一轮里哪些源真的给出过候选(哪怕候选被判-1分),哪些一条
    // 候选都没给——直接从已经收到的 candidates 里反推,跟引擎侧
    // lyricSourcesResponded(enrich.go)同一个判据("给没给"不看分数),不需要额外的
    // 网络请求或后端改动:candidates 本来就包含被拒绝的候选(比如"无时间戳"那些),
    // 每一行 stdout 都会带着目前收到的全部候选重新发一遍。
    private var respondedSources: Set<String> {
        Set(candidates.map(\.source))
    }

    // 传输层就没打通的源:引擎对这一轮一个 HTTP 响应都没拿到的源报 dns_failed / connect_failed / server_error
    // (sourcebreaker.go 的传输层分类),对上游不可用的 AMLL 报 upstream_unreachable(searchcli.go),经
    // sourceFailureReasonCodes 传到这里。空状态据此把「连不上」和「未返回候选」分开说:networkLooksDown 要求进程内
    // 所有请求都失败,只有部分源的域名解析不了时它是 false。
    // 四个代码的顺序就是展示顺序。这份表是 Go 侧 lyricSourceTransportFailureOrder + upstream_unreachable 的手抄,
    // lyricsourcefailure_test.go(TestSwiftSearchSheetTransportCodesMatchGo)钉着两边一致;少一个,那个代码的源会
    // 掉进「其余 N 个源」。
    private static let transportFailureCodes = ["dns_failed", "connect_failed", "server_error", "upstream_unreachable"]

    /// 按失败代码分组的没连上的源;组内源的顺序跟名单一致。给过候选的源无论代码如何都不算
    /// (引擎那边本来就不会给它们代码,这里再守一道)。
    private var unreachableSourcesByCode: [(code: String, sources: [String])] {
        Self.transportFailureCodes.compactMap { code in
            let sources = Self.allLyricSourceNames.filter {
                !respondedSources.contains($0) && sourceFailureReasonCodes[$0] == code
            }
            return sources.isEmpty ? nil : (code, sources)
        }
    }

    /// 空状态里一行一组:「**原因**：源 A、源 B」,原因加粗、源名常规。跟 LyricSourceFailureReason 给「歌词源可用情况」
    /// 明细用的整句解释是两个场合,这里只要一个名词短语。源名用「、」拼,同 LyricsDecisionSheet「本轮应答的源：%@」。
    ///
    /// 模板只有一个 key:拿 U+FFFC(对象替换符,正文里不会出现)当占位符格式化一次,再按它切开、照原顺序拼回去,
    /// `%@` 以外的部分就是原因。某种语言把 `%@` 挪到句首或句中也只加粗原因那部分,按标点切分做不到这一点。
    private static func transportFailureLine(_ code: String, sources: [String]) -> Text {
        let names = sources.map(sourceDisplayName).joined(separator: "、")
        // `case "<code>":` 这几个字面量是跨语言契约的锚点,lyricsourcefailure_test.go 的
        // TestSwiftSearchSheetTransportCodesMatchGo 直接在源码里搜它们 —— 改写法前先改那个测试。
        let template: String
        switch code {
        case "dns_failed": template = L10n.t("域名解析失败（DNS）：%@")
        case "connect_failed": template = L10n.t("连接失败或超时：%@")
        case "server_error": template = L10n.t("服务器报错（5xx）：%@")
        case "upstream_unreachable": template = L10n.t("无法连接上游源，未能查询：%@")
        default: template = code + ": %@"
        }
        let sentinel = "\u{FFFC}"
        let parts = String(format: template, sentinel).components(separatedBy: sentinel)
        // 模板里没有 `%@`(翻译把占位符漏了)时只切得出一段:整段加粗、源名照旧补在后面,
        // 宁可样式不完美也不能把源名吞掉。
        guard parts.count >= 2 else { return Text(parts[0]).bold() + Text("：" + names) }
        return Text(parts[0]).bold() + Text(names) + Text(parts.dropFirst().joined(separator: sentinel))
    }

    @State private var showSourceAvailability = false

    /// 这一轮**开着**的源(rawValue)。开搜那一刻从 FeatureSettingsStore 快照——引擎子进程
    /// 起跑时读的是同一份 features.json,所以这份集合就是它这一轮**采用结果**的那几个;搜索中途在
    /// 设置里开关源不改这一轮的标注(下次「重新搜索」才生效),跟候选一样是"这一轮"的事实。
    /// 也就是引擎这一轮**真正发了请求**的那几个:调度(runLyricProvider)按 lyricRoundPlan.decide
    /// 对关掉的源直接回空结果、不发请求(lyricproviderrun.go)。引擎那边改成「查了但不采用」时,这条注释和
    /// disabledSourceRow 的 .help 措辞要一起改。
    /// 用途只有一个:「歌词源可用情况」把没开的源标成「未启用」而不是「未返回候选」,不藏掉。徽标的分母**不**用它,
    /// 用引擎报的 sourcesTotal,见下。
    /// 空集 = 还没开搜(徽标那时也不显示);行列表把空集当"全开"处理,别把九行全标成未启用。
    @State private var enabledSources: Set<String> = []

    // 候选表头右边那颗「x/y」+ 点开的可用情况列表。一打开面板就在(表头不能等第一行才冒出来,下面的列表会跟着跳)。
    //
    // 分母是引擎报的 sourcesTotal(它只数用户开着的源,见 enrich.go lyricSearchUpdateFunc
    // 的注释),跟进度那对「(x/y)」同一个数,用户关掉一个源时两处的分母一致。还没收到第一行时先用这一轮开着的
    // 源数(availabilityDenominator)。那时分子是 0,但正下方那行写着「正在查询各个歌词源…」,读不成「零个可用」。
    // 分子数"给过候选的联网歌词源":引擎的 filterEnabledLyricSources 保证候选里没有关掉的源;播放器自己的歌词(本地 .lrc、
    // 洛雪、KKBOX 等)也会进候选,分母不数它们,分子也不数,不然会出现「16/15」。
    private var sourceAvailabilityBadge: some View {
        Button {
            showSourceAvailability = true
        } label: {
            Label {
                Text("\(Self.allLyricSourceNames.filter(respondedSources.contains).count)/\(availabilityDenominator)").monospacedDigit()
            } icon: {
                Image(systemName: "antenna.radiowaves.left.and.right")
            }
        }
        .controlSize(.small)
        .settingsGlassButtons()
        .help(L10n.t("本轮给出候选的歌词源数量，点按查看详情"))
        .popover(isPresented: $showSourceAvailability, arrowEdge: .bottom) {
            sourceAvailabilityList
        }
    }

    /// 徽标的分母:引擎报了就用它;还没收到第一行时先用这一轮开着的源数(引擎子进程读的是同一份 features.json,
    /// 随后报的通常就是这个数),还没开搜过时用设置里开着的源数。
    private var availabilityDenominator: Int {
        if sourcesTotal > 0 { return sourcesTotal }
        return enabledSources.isEmpty ? FeatureSettingsStore.shared.lyricsSources.count : enabledSources.count
    }

    /// 列表行序:开着的源在前(名单序),关掉的沉底——用户看这张表是想知道"查了的那几个怎么样",
    /// 没查的排后面不打断视线。enabledSources 为空(还没开搜)按全开处理。
    private var sourceAvailabilityRows: [(source: String, enabled: Bool)] {
        let names = Self.allLyricSourceNames
        let enabled = enabledSources.isEmpty ? Set(names) : enabledSources
        return names.filter { enabled.contains($0) }.map { ($0, true) }
            + names.filter { !enabled.contains($0) }.map { ($0, false) }
    }

    private var sourceAvailabilityList: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("歌词源可用情况"))
                .font(.headline)
            // "给过候选"≠"这条候选能用"——一个源明确回过一份被拒绝的候选(比如没时间戳、
            // 语言不对),跟它压根没回应(超时/限速/真的没收录这首歌),是两回事,分开
            // 标出来才不会把"回应了但不好"和"根本没回应"混为一谈。用户关掉的源又是第三回事
            // ——这一轮压根没查它,单独一档,见 disabledSourceRow。
            ForEach(sourceAvailabilityRows, id: \.source) { row in
                if row.enabled {
                    sourceAvailabilityRow(row.source)
                } else {
                    disabledSourceRow(row.source)
                }
            }
        }
        .padding(14)
        .frame(minWidth: 280, maxWidth: 360)
    }

    private func sourceAvailabilityRow(_ source: String) -> some View {
        // "曲库里有这首歌、但平台没有歌词"是第四档,排在最前面判:它比下面
        // 「已返回候选 / 未返回候选」那对二分**更确定**——那两档只说了"给没给候选",而这一档
        // 说的是"为什么没给"。这个源不会同时出现在 respondedSources 里(引擎侧的搭车
        // 标记被 filterEnabledLyricSources 过滤掉了,不算候选),所以两者不会打架。
        if let found = tracksFoundNoLyrics.first(where: { $0.source == source }) {
            return AnyView(noLyricsSourceRow(source, found: found))
        }
        return AnyView(respondedSourceRow(source))
    }

    /// 命中了曲目、但平台没有歌词的那一行。图标用信息感的感叹号而不是叉:这不是失败,
    /// 是一个有内容的答复。副标题如实列出它匹配到的是哪首歌 —— 用户的疑问正是"是不是搜错了"。
    private func noLyricsSourceRow(_ source: String, found: LyricsSearchService.TrackFoundNoLyrics) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle")
                    .foregroundStyle(.blue)
                    .accessibilityHidden(true)
                Text(sourceDisplayName(source))
                if sourceIsCustom(source) { LyricPluginCustomBadge() }
                Spacer()
                Text(L10n.t("已匹配，无歌词"))
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            // 源一个元数据都没给时 noLyricsMatchDescription 返回空串 —— 那时整行不显示,
            // 别留一条占着 spacing 的空 Text(状态列已经把结论说完了)。
            let matched = Self.noLyricsMatchDescription(found)
            if !matched.isEmpty {
                Text(matched)
                    .font(.caption)
                    .foregroundStyle(.blue)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 22) // 跟上面图标对齐,不是贴着面板左缘(同 reason 那行)
            }
        }
    }

    /// "已匹配：歌名 · 歌手 · 2:47"——冒号后只列**拿得到**的那几项(各字段都可能为空,见
    /// TrackFoundNoLyrics),一项都没有时整行不显示(返回空串,调用方据此跳过)。结论右侧状态列已经写着
    /// 「已匹配，无歌词」,这一行只交代匹配到的是哪一条。
    static func noLyricsMatchDescription(_ found: LyricsSearchService.TrackFoundNoLyrics) -> String {
        var parts: [String] = []
        if !found.title.isEmpty { parts.append(found.title) }
        if !found.artist.isEmpty { parts.append(found.artist) }
        if found.durationSecs > 0 {
            parts.append(LyricsCandidateDuration.clock(found.durationSecs))
        }
        guard !parts.isEmpty else { return "" }
        return String(format: L10n.t("已匹配：%@"), parts.joined(separator: " · "))
    }

    private func respondedSourceRow(_ source: String) -> some View {
        let responded = respondedSources.contains(source)
        // 失败原因分两层(见 searchcli.go 的 lyricSourceFailureReasons 头注):几个源
        // (netease/lyricfind 等)特有的具体原因(限流、token 失效这类),加上任何源
        // 都可能报的传输层通用原因(dns_failed / connect_failed / server_error,分类在
        // sourcebreaker.go 的传输层失败分类)。两层都没命中才是 nil,如实只显示
        // "未返回候选",不编一个没核实过的理由。sourceFailureReasonCodes 里存的是稳定代码,经
        // LyricSourceFailureReason 翻成当前 App 界面语言的人话再显示,见该类型的头注。
        let reason = responded ? nil : sourceFailureReasonCodes[source].map {
            LyricSourceFailureReason.text(forCode: $0, resumeAt: sourceResumeAt[source].map { Date(timeIntervalSince1970: $0) })
        }
        // 搜索还在进行、这个源既没回候选也没报失败:它还在查,别打叉说「未返回候选」。搜完
        // (isSearching==false)或已报失败原因才算定论(见 09 章决策 558)。
        let stillSearching = !responded && reason == nil && isSearching
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if stillSearching {
                    ProgressView().controlSize(.small).frame(width: 16, height: 16)
                } else {
                    Image(systemName: responded ? "checkmark.circle.fill" : "xmark.circle")
                        .foregroundStyle(responded ? .green : .secondary)
                        .accessibilityHidden(true)
                }
                Text(sourceDisplayName(source))
                if sourceIsCustom(source) { LyricPluginCustomBadge() }
                Spacer()
                Text(responded ? L10n.t("已返回候选") : (stillSearching ? L10n.t("搜索中…") : L10n.t("未返回候选")))
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            if let reason {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 22) // 跟上面图标对齐,不是贴着面板左缘
            }
        }
    }

    /// 用户在设置里关掉的源:引擎这一轮根本没查它(lyricproviderrun.go lyricRoundPlan.decide,见 enabledSources 的注释),既不是「已返回候选」
    /// 也不是「未返回候选」,别并进「未返回候选」。
    /// 空心减号 + 第三级灰,比「未返回候选」的叉再退一级:它不是结果。不给失败原因(引擎的
    /// lyricSourceFailureReasons 对没开的源不发代码)。文案复用账号页那条「未启用」;悬停说明在哪开。
    private func disabledSourceRow(_ source: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "minus.circle")
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text(sourceDisplayName(source))
                .foregroundStyle(.secondary)
            if sourceIsCustom(source) { LyricPluginCustomBadge() }
            Spacer()
            Text(L10n.t("未启用"))
                .foregroundStyle(.tertiary)
        }
        .font(.callout)
        .help(L10n.t("已在「设置 → 歌词 → 歌词来源」中关闭，本轮未查询"))
    }

    // 未返回候选的源,查得到具体原因的那几个——给 sourceAvailabilityList
    // 那颗弹出面板用,见 LyricsSearchService.SearchUpdate.sourceFailureReasonCodes 的注释。
    @State private var sourceFailureReasonCodes: [String: String] = [:]
    // 额度用完的源几点恢复,跟 sourceFailureReasonCodes 同一批到、同一批清。
    @State private var sourceResumeAt: [String: Double] = [:]

    @State private var isSearching = false
    // 这一轮已经回来几个源 / 一共几个 —— 给 searchProgressText 算「还有 N 个源在搜」,让干等的时候知道进度在动。
    // 总数为 0(还没收到任何一行)时不写数。
    @State private var sourcesDone = 0
    @State private var sourcesTotal = 0
    // 第几轮全源检索(引擎兜底轮每轮把开着的源重扫一遍),给 searchProgressText 的
    // 「第 N 轮」用,语义见 LyricsSearchService.SearchUpdate.round。
    @State private var searchRound = 1
    // searchGeneration:第几轮搜索。load() 有三个入口(.task 首次进入、「重新搜索」按钮、输入框 .onSubmit),
    // 上一轮没结束时都能开下一轮。每轮发一个自增序号,进度回调和收尾都先核对自己还是不是最新那一轮,不是就整段丢弃:
    // 不然慢的旧一轮后返回会把新查询词的候选盖掉,还把 isSearching 提前关掉。
    @State private var searchGeneration = 0
    /// 候选封面的预热:每批候选到达时换成新的一份,换轮次、关面板时取消。
    @State private var coverPrewarm: Task<Void, Never>?
    @State private var loadError: String?
    /// 这一轮的请求是不是全部失败(引擎侧统计,见 LyricsSearchService.SearchUpdate):一个候选都没有时,据此把
    /// 「网络不通」跟「这首歌没有网络歌词」分开说。
    @State private var networkLooksDown = false
    /// 有源明确说这首是纯音乐(SearchUpdate.instrumental):一个候选都没有时单独说,不跟「都没找到」共用一句。
    @State private var instrumental = false
    /// 曲库里有这首歌、但平台上没有歌词文本的那几个源(SearchUpdate.tracksFoundNoLyrics):匹配是对的,空状态里说清
    /// 是哪几个源、匹配到了哪一条,别跟「都没找到」共用一句。
    @State private var tracksFoundNoLyrics: [LyricsSearchService.TrackFoundNoLyrics] = []
    /// 选中的候选的 id(搜索结果就是来源名,存着的那一版见 Candidate.id)。
    @State private var selectedSource: String?
    /// selectedSource 现在的值是用户自己选的(点了一行或按了方向键)。还是自动选的时候,每来一批候选都重新评估一次
    /// 该选哪条(在用的那条不一定第一批就到);用户选过之后不再自动改选。
    @State private var userPickedSource = false

    // 候选列表的点选、方向键都经这层 Binding 写回,只有经这层写回的(用户点了一行或按了方向键)
    // 才会把 userPickedSource 标记为 true;代码自己改选中(load 里的自动选)直接写 selectedSource。
    private var selectedSourceBinding: Binding<String?> {
        Binding(
            get: { selectedSource },
            set: { newValue in
                selectedSource = newValue
                userPickedSource = true
            }
        )
    }

    // 可编辑的查询关键词,初始值取自 originalXxx——默认就是"现有逻辑"那套查询。
    @State private var artist: String
    @State private var title: String
    @State private var album: String
    /// 宿主给的「在用的来源 / 正文指纹 / 纯音乐标记」的最新值。load() 里逐批到达的回调捕获的是起跑那一刻的视图副本,
    /// 读 let 属性拿到的是旧值(独立小窗搜索途中宿主刷新了来源,自动选中会落到旧来源上);这几处一律读这只盒子,
    /// 宿主一变就由下面的 onChange 更新。
    @State private var host: HostValues

    private final class HostValues {
        var source: String?
        var fingerprint: String?
        var instrumental: Bool
        var pick: ManualPickLock.Mark

        init(source: String?, fingerprint: String?, instrumental: Bool, pick: ManualPickLock.Mark) {
            self.source = source
            self.fingerprint = fingerprint
            self.instrumental = instrumental
            self.pick = pick
        }
    }

    init(artist: String, title: String, album: String, songKey: String, currentSource: String?, currentFingerprint: String? = nil,
         currentPick: ManualPickLock.Mark = .none,
         durationSecs: Double,
         isMarkedInstrumental: Bool, onSetInstrumental: @escaping (Bool) async -> Bool,
         onAutoMatch: @escaping (@escaping (Int, Int) -> Void) async -> AutoMatchOutcome?,
         onApply: @escaping (LyricsSearchService.Candidate) async -> ApplyOutcome,
         onUndo: @escaping (String) async -> EnrichEditChannel.Result) {
        self.originalArtist = artist
        self.originalTitle = title
        self.originalAlbum = album
        self.songKey = songKey
        self.currentSource = currentSource
        self.currentFingerprint = currentFingerprint
        self.currentPick = currentPick
        self.durationSecs = durationSecs
        self.isMarkedInstrumental = isMarkedInstrumental
        self._host = State(initialValue: HostValues(source: currentSource, fingerprint: currentFingerprint,
                                                    instrumental: isMarkedInstrumental, pick: currentPick))
        self.onSetInstrumental = onSetInstrumental
        self.onAutoMatch = onAutoMatch
        self.onApply = onApply
        self.onUndo = onUndo
        self._artist = State(initialValue: artist)
        self._title = State(initialValue: title)
        self._album = State(initialValue: album)
    }

    private var isDirty: Bool {
        artist != originalArtist || title != originalTitle || album != originalAlbum
    }

    /// 这首歌眼下是不是标成了纯音乐:面板里切过就认切过之后的,没切过认宿主给的。
    private var markedInstrumental: Bool { instrumentalOverride ?? host.instrumental }

    /// 「这次搜索是为哪首歌开的」——三个原始字段拼成的标识,给下面 `.task(id:)` / `.onChange`
    /// 用。「搜索歌词…」窗口(`LyricsQuickSearchWindow`)开着期间换歌再点一次、或从歌词管理换一首再点,会把新曲目喂进来。
    /// 缓存 key 和时长也并进来:小窗在同名同专辑的两份录音(`~durN` 变体)之间换歌时三段字段一样,不并的话不重搜、
    /// 分数按上一首的时长算,采纳也会记到新那首名下。
    private var searchSubject: String {
        [originalArtist, originalTitle, originalAlbum, songKey, String(durationSecs)].joined(separator: "\u{1F}")
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: Self.sidebarWidth)
                .padding(.leading, Self.panelInset)
                .padding(.vertical, Self.panelInset)
            detail
        }
        // 标题栏是透明的(场景挂 .windowStyle(.hiddenTitleBar)),内容铺到最顶上,红绿灯压在侧栏顶部那一截里。
        .ignoresSafeArea()
        .frame(minWidth: Self.minimumSize.width, idealWidth: Self.defaultSize.width, maxWidth: .infinity,
               minHeight: Self.minimumSize.height, idealHeight: Self.defaultSize.height, maxHeight: .infinity)
        .background(WindowSurfaceCapture(surface: windowSurface).frame(width: 0, height: 0))
        .environment(\.previewHostVisible, windowSurface.isVisible)
        // 「搜索歌词…」独立窗口是 `if let context { LyricsSearchSheet(...) }`,开着时换歌再点一次会把新 context 喂进来,
        // 而 Optional 从 A 换成 B 是同一个视图身份:@State 不会重取 initialValue,`.task {}` 也不会重跑。换歌时这里把
        // 查询词、采纳记录重置,搜索挂在 `.task(id: searchSubject)` 上;不然面板留着上一首的候选,onApply 却已经捕获
        // 新曲目的 key,采纳会把上一首的歌词写进这一首。
        // 别改成让宿主 `.id(context.key)` 整棵重建:重建时新面板的 .task 先起、旧面板的任务取消与 onDisappear 后到,
        // 两边的收尾交错。`.task(id:)` 先取消旧任务再起新任务;`.onChange` 在更新阶段同步触发,load() 起跑时查询词
        // 已经是新曲目的。
        .onChange(of: isSongPlaying, initial: true) { _, playing in
            if playing { playedWhileOpen = true }
        }
        .onChange(of: searchSubject) { _, _ in
            subjectGeneration += 1
            playedWhileOpen = isSongPlaying
            artist = originalArtist
            title = originalTitle
            album = originalAlbum
            // 换了歌,上一首采纳过什么跟这一首无关;回声也别留着误导。
            appliedSource = nil
            appliedFingerprint = nil
            appliedPick = .none
            applyFeedback = nil
            pendingUndo = nil
            instrumentalOverride = nil
            autoMatchLine = nil
            // 上一首那一轮还在跑也不挂在这一首上;按钮由 LyricsRematchActivity 挡着,等那一轮跑完。
            autoMatching = false
            keptCurrentHit = nil
            importedCandidate = nil
            takePendingImport()
        }
        .onAppear { takePendingImport() }
        .onReceive(AppActions.shared.lyricsImportRequests) { takePendingImport() }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            Task { await importFiles(files) }
            return true
        } isTargeted: { importDropTargeted = $0 }
        .overlay { if importDropTargeted { importDropOverlay } }
        .onChange(of: currentSource) { _, value in
            host.source = value
            appliedSource = nil
            appliedFingerprint = nil
            appliedPick = .none
            storedCandidate = makeStoredCandidate()
            keepCurrentHit()
            autoSelect()
        }
        .onChange(of: currentFingerprint) { _, value in
            host.fingerprint = value
            appliedSource = nil
            appliedFingerprint = nil
            appliedPick = .none
            storedCandidate = makeStoredCandidate()
            keepCurrentHit()
            autoSelect()
        }
        .onChange(of: currentPick) { _, value in
            host.pick = value
            appliedSource = nil
            appliedFingerprint = nil
            appliedPick = .none
        }
        .onChange(of: isMarkedInstrumental) { _, value in
            host.instrumental = value
            instrumentalOverride = nil
        }
        // 标上 / 撤掉纯音乐(宿主给的或面板里切的):存着的那一版跟着重建。标着时它建不出来,撤标之后不重建的话
        // 「当前使用」那一块一直空着,要点「重新搜索」才回来。
        .onChange(of: markedInstrumental) { _, _ in
            storedCandidate = makeStoredCandidate()
            autoSelect()
        }
        // 换看另一条候选时重新跟随播放:手动滚动只暂停当前这一条的跟随,不带到下一条。
        .onChange(of: selectedSource) { _, _ in
            revealSelection()
            followPlayback = true
        }
        .task(id: searchSubject) { await load() }
        // 关闭/采纳/Esc 任何一条退出路径都把还在跑的引擎子进程停掉 —— 不停的话它会继续对各源发请求、把兜底轮跑完,
        // NDJSON 还在往已消失的视图里灌(search 内的 withTaskCancellationHandler 是第二层,取消幂等,两层谁先到都行)。
        // 只停这个面板自己发起的那一轮,另一扇窗里的搜索不受影响。代号先换掉:杀进程那一刻管道里剩的、已经排进主队列的
        // 几行进度还会来,换了代号它们一进门就被丢掉,不会再起一次没人管的封面预热。
        .onDisappear {
            // 关窗之后不能再撤:回声连同「撤销」一起收掉。
            pendingUndo = nil
            applyFeedback = nil
            searchGeneration += 1
            LyricsSearchService.shared.cancelRunning(for: searchOwner)
            coverPrewarm?.cancel()
            coverPrewarm = nil
        }
    }

    // MARK: - 侧栏(查询词 + 候选)

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 红绿灯落在这一截里;垫拖拽区,按住这里能拖窗口。高度让查询卡从标题栏(连工具栏
            // 66pt)下面开始:那一条是系统的拖拽区,在里面按住拖动挪的是窗口,输入框里拖选文字会变成拖窗口。
            Color.clear
                .frame(height: 48)
                .background(WindowDragHandle())
            queryCard
            searchActions
            importedSection
            currentSection
            candidatesHeader
            candidatesSection
            reportLyricsLink
        }
        .padding(.horizontal, 12)
        // 列表滚到底时别把行画到侧栏圆角外面。
        .clipShape(RoundedRectangle(cornerRadius: Self.panelCornerRadius, style: .continuous))
        .settingsCardBackground(cornerRadius: Self.panelCornerRadius)
    }

    /// 「找不到对的歌词？」:打开 GitHub 的歌词类 issue 表单,歌名、歌手、专辑、现在用的来源、这一轮返回了候选的来源已经
    /// 填好(见 14 章决策 59)。歌曲信息用打开面板时那首歌的,不用改过的查询词。
    private var reportLyricsLink: some View {
        Button {
            FeedbackReporter.openLyricsIssue(FeedbackLinks.LyricsReport(
                song: originalTitle, artist: originalArtist, album: originalAlbum,
                source: reportedCurrentSource,
                answered: Self.feedbackSourceNames(Self.allLyricSourceNames.filter(respondedSources.contains))
                    .joined(separator: L10n.t("、"))))
        } label: {
            Label(L10n.t("未找到正确的歌词？可在 GitHub 反馈"), systemImage: "exclamationmark.bubble")
        }
        .buttonStyle(.link)
        .font(.callout)
        .padding(.horizontal, 4)
        .padding(.bottom, 10)
    }

    /// 歌词反馈里「现在用的来源」,跟「当前使用」徽标同一个判据:本次面板里采纳过就是刚采纳的那条;标成纯音乐时这首
    /// 没有在用的歌词,留空。
    private var reportedCurrentSource: String {
        guard !markedInstrumental, let source = effectiveCurrentSource, !source.isEmpty else { return "" }
        return Self.feedbackSourceName(source)
    }

    /// 写进公开 issue 表单的来源名:自定义来源一律写成「自定义歌词来源」,不带脚本的名字和 id。
    static func feedbackSourceName(_ source: String) -> String {
        LyricPluginSource.isPlugin(source) ? L10n.t("自定义歌词来源") : sourceDisplayName(source)
    }

    /// 同上,几个自定义来源并成一项,顺序不变。
    static func feedbackSourceNames(_ sources: [String]) -> [String] {
        var seen = Set<String>()
        return sources.map(feedbackSourceName).filter { seen.insert($0).inserted }
    }

    // 三个可编辑的查询维度——默认展示这首歌本身的元数据,.task(id:) 直接拿这三个初始值发起搜索;
    // 改了之后要显式点"重新搜索"(或者在任一输入框按下 Enter)才会真的重新发起查询,不会敲一个字就
    // 发一次网络请求。一栏一行:栏名在左(框里有内容时占位文字就看不见了,单看内容分不清哪栏是歌名
    // 哪栏是专辑),输入框占满剩下的宽度;栏名那一列由 Grid 对齐、宽度跟着最长的栏名走(英文的
    // Artist / Album 比中文长)。挂 help:很长的歌名 / 专辑在侧栏里装不下,悬停看全文。
    private var queryCard: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 0) {
            queryRow(L10n.t("歌名"), text: $title)
            Divider()
            queryRow(L10n.t("歌手"), text: $artist)
            Divider()
            queryRow(L10n.t("专辑"), text: $album)
        }
        .padding(.horizontal, 12)
        .settingsCardBackground(cornerRadius: 12, inSheet: true)
        .onSubmit { Task { await load() } }
    }

    private func queryRow(_ label: String, text: Binding<String>) -> GridRow<some View> {
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
            TextField("", text: text)
                .textFieldStyle(.plain)
                .accessibilityLabel(label)
                .help(text.wrappedValue)
                .frame(minHeight: 32)
        }
    }

    // 搜索途中也允许再点:上一轮会被 load() 里的 searchGeneration 判作废,子进程
    // 也会被 LyricsSearchService 按同一发起方顶掉、杀掉(连点时两次起进程至少隔 1 秒,见 minRelaunchInterval)。
    // 改了关键词却要等上一轮连兜底轮跑完才能重搜,是没道理的等待。
    private var searchActions: some View {
        HStack(spacing: 8) {
            Button { Task { await load() } } label: {
                Label(L10n.t("重新搜索"), systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .settingsGlassButtons()
            .keyboardShortcut("r", modifiers: .command)
            .help(L10n.t("快捷键：⌘R"))
            .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
            if isDirty {
                Button(L10n.t("恢复原信息")) {
                    artist = originalArtist
                    title = originalTitle
                    album = originalAlbum
                }
                .buttonStyle(.link)
            }
        }
    }

    /// 候选列表的表头:「候选 N」,搜索期间同一行接着进度,右边是歌词源可用情况徽标。进度不另起一行:整块高度从打开到
    /// 搜完都不变,候选陆续到达、搜完收起进度时下面的列表都不跳,搜完也不在表头和第一条候选之间留一截空行。
    private var candidatesHeader: some View {
        HStack(alignment: .center, spacing: 6) {
            Text(L10n.t("候选"))
                .font(.headline)
            Text("\(searchResults.count)")
                .font(.headline)
                .foregroundStyle(.secondary)
            // 搜索中接一句进度(searchProgressText)。放不下时截尾,徽标不让位。
            if isSearching {
                ProgressView().controlSize(.small)
                    .padding(.leading, 4)
                Text(searchProgressText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 6)
            sourceAvailabilityBadge
                .layoutPriority(1)
        }
        .frame(height: 24)
        .padding(.top, 6)
        .padding(.horizontal, 4)
    }

    /// 「导入的歌词」那一块:导入的文件做成的那条候选,摆在「当前使用」上面。右边的叉把它收掉。
    @ViewBuilder
    private var importedSection: some View {
        if let imported = importedCandidate {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(L10n.t("导入的歌词"))
                        .font(.headline)
                    Spacer(minLength: 0)
                    Button {
                        importedCandidate = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help(L10n.t("移除导入的歌词"))
                    .accessibilityLabel(L10n.t("移除导入的歌词"))
                }
                .padding(.horizontal, 4)
                candidateRow(imported)
            }
            .padding(.top, 6)
        }
    }

    /// 文件拖到面板上方时盖在整张面板上的提示。
    private var importDropOverlay: some View {
        RoundedRectangle(cornerRadius: Self.panelCornerRadius, style: .continuous)
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
            .background(Color.accentColor.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: Self.panelCornerRadius, style: .continuous))
            .overlay {
                Label(L10n.t("松开即可导入歌词文件"), systemImage: "square.and.arrow.down")
                    .font(.title3.weight(.medium))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
            }
            .padding(Self.panelInset)
            .allowsHitTesting(false)
    }

    /// 「当前使用」那一块:这首现在用的那一版单独摆在候选表头上面,跟搜索结果分开。没有在用的歌词时整块不出。
    @ViewBuilder
    private var currentSection: some View {
        if let current = currentShown {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.t("当前使用"))
                    .font(.headline)
                    .padding(.horizontal, 4)
                candidateRow(current)
                // 正在放这首、屏上换成了这个播放器自家那份(09 章决策 351):「当前使用」标的是主歌词,这里照实说屏上用的是哪份。
                if isSongPlaying, let shown = nowPlaying.playerLyrics {
                    Label(playerLyricsVersionText(bundleID: shown.bundleID, source: shown.source, shiftMs: shown.shiftMs),
                          systemImage: "arrow.triangle.swap")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
            }
            .padding(.top, 6)
        }
    }

    /// 侧栏下半截。有搜索结果时是列表,中途出错的一行提示挂在列表上面。一条搜索结果都没有时:右边有「当前使用」那条的
    /// 预览,搜完的结论挂在这里(`searchConclusion`);连那条都没有时右边是整页的结论(detailContent)。
    @ViewBuilder
    private var candidatesSection: some View {
        if let msg = loadError, !shownCandidates.isEmpty {
            Label(msg, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
                .lineLimit(2)
                .padding(.horizontal, 4)
        }
        if searchResults.isEmpty {
            searchConclusion
            Spacer(minLength: 0)
        } else {
            excludedConclusion
            candidateList
        }
    }

    /// 搜完、列表里只剩「不可用」那一组时,列表上面一张小卡:搜到的都用不了,别的源为什么没给。行文同 `searchConclusion`。
    /// 见 11 章决策 175。
    @ViewBuilder
    private var excludedConclusion: some View {
        let layout = sidebarLayout
        if !isSearching, loadError == nil, layout.onlyExcluded {
            let groups = unreachableSourcesByCode
            let unreachableCount = groups.reduce(0) { $0 + $1.sources.count }
            let answered = Self.allLyricSourceNames.filter(respondedSources.contains).count
            let silentCount = max(0, sourcesTotal - answered - unreachableCount - tracksFoundNoLyrics.count)
            VStack(alignment: .leading, spacing: 4) {
                // 除了不可用的没有别的可选(没有当前使用、也没导入)时,说的就是「都没找到可用的」。
                conclusionTitle(layout.excludedForced ? L10n.t("已启用的歌词源均未找到可用的候选") : L10n.t("其他候选均不可用"),
                                systemImage: "exclamationmark.triangle")
                Group {
                    ForEach(groups, id: \.code) { group in
                        Self.transportFailureLine(group.code, sources: group.sources)
                    }
                    if instrumental {
                        Text(L10n.t("有歌词源将这首歌曲标记为纯音乐，无可用的候选歌词"))
                    }
                    if !tracksFoundNoLyrics.isEmpty {
                        Text(String(format: L10n.t("%@ 已匹配到该曲目，无歌词文本"),
                                    tracksFoundNoLyrics.map { sourceDisplayName($0.source) }.joined(separator: "、")))
                    }
                    if silentCount > 0 {
                        Text(String(format: L10n.plural("其余 %@ 个源未返回候选", count: silentCount), "\(silentCount)"))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .settingsCardBackground(cornerRadius: 10, inSheet: true)
        }
    }

    /// 搜完、除了「当前使用」那条没有别的候选时,侧栏里一张小卡说这一轮的结论。判断顺序同 detailContent 的空状态;
    /// 右边被那条的预览占着,整页的空状态出不来。见 11 章决策 102。
    @ViewBuilder
    private var searchConclusion: some View {
        if !isSearching, loadError == nil, searchResults.isEmpty, currentShown != nil {
            VStack(alignment: .leading, spacing: 4) {
                if !candidates.isEmpty {
                    conclusionTitle(L10n.t("搜索结果仅有当前使用的歌词"), systemImage: "checkmark.circle")
                } else if networkLooksDown {
                    conclusionTitle(L10n.t("无法连接任何歌词源"), systemImage: "wifi.slash")
                } else if !unreachableSourcesByCode.isEmpty {
                    let groups = unreachableSourcesByCode
                    let unreachableCount = groups.reduce(0) { $0 + $1.sources.count }
                    conclusionTitle(sourcesTotal > 0 && unreachableCount >= sourcesTotal
                                    ? L10n.t("所有歌词源均无法连接")
                                    : String(format: L10n.plural("%@ 个歌词源无法连接", count: unreachableCount),
                                             "\(unreachableCount)"),
                                    systemImage: "wifi.exclamationmark")
                    ForEach(groups, id: \.code) { group in
                        Self.transportFailureLine(group.code, sources: group.sources)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if instrumental {
                    conclusionTitle(L10n.t("有歌词源将这首歌曲标记为纯音乐，无可用的候选歌词"), systemImage: "waveform")
                } else if !tracksFoundNoLyrics.isEmpty {
                    let names = tracksFoundNoLyrics.map { sourceDisplayName($0.source) }.joined(separator: "、")
                    conclusionTitle(String(format: L10n.t("%@ 已匹配到该曲目，无歌词文本"), names), systemImage: "music.note.list")
                } else {
                    conclusionTitle(L10n.t("已启用的歌词源均未找到可用的候选"), systemImage: "text.badge.xmark")
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .settingsCardBackground(cornerRadius: 10, inSheet: true)
        }
    }

    private func conclusionTitle(_ text: String, systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// 候选列表。不用 `List`:选中底要画成侧栏这一套的圆角浅底,`List` 的系统选中在列表拿到焦点时换成
    /// 实心强调色、字变白,行里彩色的来源名和标签会被盖住。方向键换行由 onMoveCommand 接,点一行就把焦点
    /// 交给列表。
    private var candidateList: some View {
        let layout = sidebarLayout
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(layout.main) { c in
                        candidateRow(c)
                            .id(c.id)
                    }
                    if !layout.same.isEmpty {
                        groupHeader(L10n.t("内容与其他候选相同"), count: layout.same.count, expanded: $showsSameGroup,
                                    help: L10n.t("歌词文字和每行时间均与列表中的某条候选相同，且未额外提供逐字时间轴、译文或读音"))
                        if layout.sameExpanded {
                            ForEach(layout.same) { c in
                                candidateRow(c)
                                    .id(c.id)
                            }
                        }
                    }
                    if !layout.excluded.isEmpty {
                        groupHeader(L10n.t("不可用"), count: layout.excluded.count,
                                    expanded: layout.excludedForced ? nil : $showsExcludedGroup,
                                    help: L10n.t("评分时被排除的候选（如无时间戳、语言或时长不符），自动匹配不会选用；仍可预览和采用"))
                        if layout.excludedExpanded {
                            ForEach(layout.excluded) { c in
                                candidateRow(c)
                                    .id(c.id)
                            }
                        }
                    }
                }
                .padding(.bottom, 8)
                .focusable()
                .focused($candidateListFocused)
                .focusEffectDisabled()
                .onMoveCommand { direction in moveSelection(direction, proxy: proxy) }
                .onAppear { takeListFocus() }
            }
        }
        .task(id: rowDiffInputs) {
            guard !LyricsSearchService.debugRowDiffOff else { return }
            await rowDiffs.refresh((importedCandidate.map { [$0] } ?? []) + candidates, current: currentShown)
        }
    }

    /// 整份歌词当缓存 key 用的哈希,按 UTF-8 字节算。这些 key 在主线程上每批结果、每次重画都要算,`String.hashValue`
    /// 逐个字符做 Unicode 规范化,整份歌词慢一两个数量级;写法不同、规范化后相同的两份记成两个 key,只是多算一次。
    static func byteHash(_ text: String) -> Int {
        var hasher = Hasher()
        var copy = text
        copy.withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
        return hasher.finalize()
    }

    /// 行上的对照要重算的时机:这一批候选换了、导入了一份、当前使用换了内容。
    private var rowDiffInputs: String {
        [String(candidatesRevision), importedCandidate?.id ?? "",
         currentShown.map { CandidateRowDiffStore.Input($0).key } ?? ""].joined(separator: "#")
    }

    /// 开窗、每轮搜索之后,候选列表一出来就把焦点交给它:↑ / ↓ 直接换候选,不用先点一下列表。查询词在这一轮发出之后
    /// 又改过(正在输入)时不抢。见 11 章决策 175。
    private func takeListFocus() {
        guard listFocusPending, !searchResults.isEmpty, [title, artist, album] == searchedQuery else { return }
        listFocusPending = false
        // 列表这一拍才挂上,下一拍再给焦点。
        Task { @MainActor in candidateListFocused = true }
    }

    /// 「当前使用」那一块摆的:搜索结果里有同一份(来源和正文都一样)就是搜到的那条(带分数),否则是缓存里存着的那一版,
    /// 那一版也没有就是之前几轮认出的那条(`keptCurrentHit`)。只看这一轮的 `candidates` 的话,那个源这一轮没回,
    /// 整块就没了(见 11 章决策 194)。
    /// 搜到的那条没有封面(LRCLIB 这类源不给)时用这首自己的封面,是这首的、不是借别的候选的(见 11 章决策 175)。
    private var currentShown: LyricsSearchService.Candidate? {
        guard var shown = LyricsCandidateDuplicates.currentShown(
            round: candidates, stored: storedCandidate, kept: keptCurrentHit, isCurrent: isCurrentCandidate)
        else { return nil }
        if shown.coverURL == nil { shown.coverURL = storedCandidate?.coverURL }
        return shown
    }

    /// 这一批搜索结果里有「当前使用」那条就记下来(`keptCurrentHit`)。
    private func keepCurrentHit() {
        if let hit = candidates.first(where: isCurrentCandidate) { keptCurrentHit = hit }
    }

    /// 候选列表摆的:这一轮的搜索结果,去掉已经摆进「当前使用」的那条。
    private var searchResults: [LyricsSearchService.Candidate] {
        guard let current = currentShown else { return candidates }
        return candidates.filter { $0.id != current.id }
    }

    /// 侧栏的分组:「当前使用」那条,列表里正常的一组,两个折叠组(LyricsCandidateGroups)和它们展没展开。
    private struct SidebarLayout {
        var current: LyricsSearchService.Candidate?
        var imported: LyricsSearchService.Candidate?
        var main: [LyricsSearchService.Candidate] = []
        var same: [LyricsSearchService.Candidate] = []
        var excluded: [LyricsSearchService.Candidate] = []
        var sameExpanded = false
        var excludedExpanded = false
        /// 除了「不可用」那一组没有别的可看:那一组一直展开,组头不给收起。
        var excludedForced = false

        /// 搜索结果里只剩「不可用」那一组(「当前使用」、导入的那条不算)。
        var onlyExcluded: Bool { main.isEmpty && same.isEmpty && !excluded.isEmpty }

        /// 屏上看得见的,按屏上顺序。
        var visible: [LyricsSearchService.Candidate] {
            (imported.map { [$0] } ?? []) + (current.map { [$0] } ?? []) + main + (sameExpanded ? same : [])
                + (excludedExpanded ? excluded : [])
        }
    }

    private var sidebarLayout: SidebarLayout {
        var layout = SidebarLayout(current: currentShown, imported: importedCandidate)
        let groups = LyricsCandidateGroups.groups(
            candidates.map {
                LyricsCandidateGroups.Traits(
                    source: $0.source, excluded: Self.isExcluded($0), hasWordTiming: $0.hasWordTiming,
                    hasTranslation: $0.hasTranslation, hasRomanization: $0.hasRomanization)
            },
            duplicates: duplicates)
        for c in searchResults {
            switch groups[c.source] ?? .main {
            case .main: layout.main.append(c)
            case .sameAsAnother: layout.same.append(c)
            case .excluded: layout.excluded.append(c)
            }
        }
        layout.sameExpanded = showsSameGroup
        layout.excludedForced = layout.current == nil && layout.imported == nil && layout.main.isEmpty && layout.same.isEmpty
        layout.excludedExpanded = showsExcludedGroup || layout.excludedForced
        return layout
    }

    /// 评分时被排除(分数 -1,`scoreTerms` 第一项是原因)。存着的那一版没有分数,不算。
    private static func isExcluded(_ c: LyricsSearchService.Candidate) -> Bool {
        !c.isStored && !c.isImported && (c.score < 0 || c.scoreTerms.first?.isRejection == true)
    }

    /// 侧栏里看得见、能选的,按屏上的顺序:「当前使用」那条在前,搜索结果在后,收起的组不算。↑ / ↓ 换行按它。
    private var shownCandidates: [LyricsSearchService.Candidate] {
        sidebarLayout.visible
    }

    /// 右边预览的那一条:选中的那条(在收起的组里也算),还没选中任何一条时是看得见的第一条。列表里画选中底的也是它。
    /// 选中的是存着的那一版、而它已经换成搜到的同一份时,落到搜到的那一条上。
    private var previewedCandidate: LyricsSearchService.Candidate? {
        let current = currentShown
        let candidates = (importedCandidate.map { [$0] } ?? []) + (current.map { [$0] } ?? []) + searchResults
        if let hit = candidates.first(where: { $0.id == selectedSource }) { return hit }
        if selectedSource != nil, selectedSource == storedCandidate?.id, let current { return current }
        return shownCandidates.first
    }

    /// 选中的那条落在收起的组里(自动选中、或者后到的候选把它挤进了组)时把那一组展开,列表里看得见选中底。
    private func revealSelection() {
        guard let id = selectedSource else { return }
        let layout = sidebarLayout
        if !layout.sameExpanded, layout.same.contains(where: { $0.id == id }) { showsSameGroup = true }
        if !layout.excludedExpanded, layout.excluded.contains(where: { $0.id == id }) { showsExcludedGroup = true }
    }

    /// 折叠组的组头,点一下展开 / 收起。`expanded` 为 nil 时这一组一直展开,只画组名和条数。
    private func groupHeader(_ title: String, count: Int, expanded: Binding<Bool>?, help: String) -> some View {
        let label = HStack(spacing: 6) {
            if let expanded {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .rotationEffect(.degrees(expanded.wrappedValue ? 90 : 0))
                    .accessibilityHidden(true)
            }
            Text(title)
            Text("\(count)")
                .foregroundStyle(.tertiary)
            Spacer(minLength: 0)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 9)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .contentShape(Rectangle())
        return Group {
            if let expanded {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { expanded.wrappedValue.toggle() }
                } label: {
                    label
                }
                .buttonStyle(.glassListRow)
            } else {
                label
            }
        }
        .help(help)
    }

    /// 点一行:经 selectedSourceBinding 写回(记下"用户点过",之后不再自动改选),并把焦点交给列表。
    private func select(_ id: String) {
        selectedSourceBinding.wrappedValue = id
        candidateListFocused = true
    }

    /// ↑ / ↓ 换到上一条 / 下一条,跟点选同一条写回路径;滚到刚好露出那一行。
    private func moveSelection(_ direction: MoveCommandDirection, proxy: ScrollViewProxy) {
        let shown = shownCandidates
        guard let current = shown.firstIndex(where: { $0.id == previewedCandidate?.id }) else { return }
        let next: Int
        switch direction {
        case .up: next = current - 1
        case .down: next = current + 1
        default: return
        }
        guard shown.indices.contains(next) else { return }
        let id = shown[next].id
        selectedSourceBinding.wrappedValue = id
        proxy.scrollTo(id)
    }

    /// 候选自己不带借来的标注时,预览用条目现存的那份:采纳后引擎把它对到新正文上(文字一样的行接着用),预览的假名才跟采纳后一样。
    private func withStoredKana(_ c: LyricsSearchService.Candidate) -> LyricsSearchService.Candidate {
        guard c.lyricsKana.isEmpty, let kana = storedCandidate?.lyricsKana, !kana.isEmpty else { return c }
        var shown = c
        shown.lyricsKana = kana
        return shown
    }

    /// 缓存里这首现在存着的那一版,做成一条候选(没有分数)。条目读不全、标成纯音乐、没有正文、不知道来源时没有。
    /// 只有纯文本时按纯文本候选摆。
    private func makeStoredCandidate() -> LyricsSearchService.Candidate? {
        guard !LyricsSearchService.debugHidesStored, let source = host.source, !source.isEmpty,
              let entry = EnrichCacheReader.storedEntry(forKey: songKey), entry.complete, !entry.instrumental
        else { return nil }
        let plainOnly = entry.lyrics.isEmpty
        let text = plainOnly ? entry.plainLyrics : entry.lyrics
        guard !text.isEmpty else { return nil }
        // 引擎预生成的读音不算这一版自带的(搜到的同一份候选也不带),预览的「原文 + 读音」照样按设置现算。
        let roma = plainOnly ? "" : LyricsRomanization.sourceProvidedRomanization(
            entry.lyricsRoma, lyrics: text, kanaDonor: entry.lyricsKana)
        var stored = LyricsSearchService.Candidate(
            source: source, lyrics: text,
            lyricsTr: plainOnly ? "" : entry.lyricsTr, lyricsRoma: roma,
            lyricsYRC: plainOnly ? "" : entry.lyricsYRC, lyricsBG: "", lyricsTrLang: "",
            hasWordTiming: !plainOnly && !entry.lyricsYRC.isEmpty, score: 0, scoreTerms: [],
            title: originalTitle, artist: originalArtist, album: originalAlbum,
            coverURL: EnrichCacheReader.coverURL(artist: originalArtist, title: originalTitle, album: originalAlbum),
            isPlainTextOnly: plainOnly,
            lineCount: LyricsSearchService.Candidate.countLines(of: text),
            fingerprint: ManualPickLock.fingerprint(lyrics: text),
            timeline: LyricsCandidateDuplicates.lineTimestamps(text),
            isStored: true)
        stored.lyricsKana = plainOnly ? "" : entry.lyricsKana
        stored.sourceURL = entry.lyricsSourceURL
        stored.credit = plainOnly ? entry.plainLyricsCredit : entry.lyricsCredit
        stored.songLanguage = PreviewSongLanguage(engineCode: entry.songLanguage)
        return stored
    }

    // MARK: - 右侧(标题行 + 预览 / 空状态)

    private var detail: some View {
        VStack(alignment: .leading, spacing: 0) {
            detailToolbar
            nowPlayingBanner
            instrumentalBanner
            autoMatchStatus
            detailContent
        }
        // 说明条随标记出现 / 消失,按钮文字跟着换,一起过渡。
        .animation(.easeInOut(duration: 0.2), value: markedInstrumental)
    }

    /// 右侧顶上那一行:标题、回声、「标为纯音乐」。这一行正好压在透明标题栏那一截(52pt)上。
    ///
    /// 背后垫 WindowDragHandle,按住这一行能拖窗口:透明标题栏整片被内容盖住,点到的是内容,靠这块拖。
    /// 垫在背景层不影响上面的按钮各自接收点击(SwiftUI 命中测试是前景优先,背景只接住前景没吃掉的点击)。
    private var detailToolbar: some View {
        HStack(spacing: 8) {
            // 放得下就是「标题 + 带文字的按钮」;右栏窄(面板拖到最窄、英文文案更长)时先收起标题,再窄才把两颗按钮
            // 收成图标(悬停说明、无障碍标签照留)——「标为纯音乐」要带文字,能留就留(决策 50)。
            ViewThatFits(in: .horizontal) {
                toolbarRow(showsTitle: true, iconOnly: false)
                toolbarRow(showsTitle: false, iconOnly: false)
                toolbarRow(showsTitle: false, iconOnly: true)
            }
        }
        .padding(.leading, 22)
        .padding(.trailing, 14)
        .frame(height: 52)
        .background(WindowDragHandle())
        .background {
            // 不画「关闭」(左上角的红灯就是),Esc 照样关:一颗不可见的按钮接 cancelAction,同设置页 ⌘F 那颗。
            Button("") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }

    // candidates 陆续到达、isSearching 才是"是否还没结束"的唯一依据——不能用
    // "candidates.isEmpty"反过来判断有没有搜索完:目前为止一个候选都还没到手,不代表
    // 全部源已经查完了(可能只是跑得快的那几个还没轮到),那样会把"还在搜"误判成
    // "查完了、真的什么都没有",提前弹出"没找到候选"的空状态提示。
    @ViewBuilder
    private var detailContent: some View {
        // 已经收到候选时出错(比如后面的源把子进程带崩了)不整页换成报错:到手的候选照样能挑,报错挪到侧栏列表上方一行。
        if let msg = loadError, shownCandidates.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 32))
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(msg).font(.callout).multilineTextAlignment(.center).padding(.horizontal, 40)
                Button(L10n.t("重试")) { Task { await load() } }
                    .settingsGlassButtons()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if shownCandidates.isEmpty {
            if isSearching {
                // 还没有候选:右边空着,进度在侧栏(candidatesSection)。占满这一栏,标题行才留在顶上。
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if networkLooksDown {
                // 跟下面「查了但没有」分开:网络不通时重试多半能查到。
                ContentUnavailableView {
                    Label(L10n.t("无法连接任何歌词源"), systemImage: "wifi.slash")
                } description: {
                    Text(L10n.t("可能是网络问题，并不代表这首歌曲无歌词"))
                } actions: {
                    Button(L10n.t("重试")) { Task { await load() } }
                        .settingsGlassButtons()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !unreachableSourcesByCode.isEmpty {
                // 排在「网络不通」(全部请求都失败)之后、「纯音乐」之前:部分源在传输层就没打通(DNS 不答 / 连不上 /
                // 只回 5xx / 上游不可用),不是查过了没有,是没查到。一组一行列出是哪些源、为什么;其余源只说「未返回候选」,
                // 别写成「没有这首歌」:里面可能有限流的、地区限制的、被 20 秒截止砍掉的。口径同「歌词源可用情况」,
                // 每个源的整句解释在头部徽标点开的明细里。
                let groups = unreachableSourcesByCode
                let unreachableCount = groups.reduce(0) { $0 + $1.sources.count }
                // sourcesTotal 是引擎报的启用源数(未启用的源不会有代码),一个不剩才算"全都"。
                let allUnreachable = sourcesTotal > 0 && unreachableCount >= sourcesTotal
                let otherCount = max(0, sourcesTotal - unreachableCount)
                ContentUnavailableView {
                    Label(allUnreachable
                          ? L10n.t("所有歌词源均无法连接")
                          : String(format: L10n.plural("%@ 个歌词源无法连接", count: unreachableCount), "\(unreachableCount)"),
                          systemImage: "wifi.exclamationmark")
                } description: {
                    VStack(spacing: 4) {
                        ForEach(groups, id: \.code) { group in
                            // 已经是拼好的 Text(理由段加粗 + 源名段常规),别再往外套一层 Text。
                            Self.transportFailureLine(group.code, sources: group.sources)
                        }
                        if groups.contains(where: { $0.code == "dns_failed" }) {
                            Text(L10n.t("常见于 VPN 或公司网络接管 DNS 的情况；浏览器能打开网页并不代表此处可以连接"))
                        }
                        if instrumental {
                            // 有源明确说这首是纯音乐,比「其余源未返回候选」更确定,不能被这个分支盖掉。复用纯音乐分支那句 key。
                            Text(L10n.t("有歌词源将这首歌曲标记为纯音乐，无可用的候选歌词"))
                        } else if !tracksFoundNoLyrics.isEmpty {
                            // 同理,「匹配到了曲目、没有歌词」也比「没连上」更确定,补一行。这里只放得下一句,不用标签-值那张表,
                            // 用词跟主分支同一套(已匹配 / 无歌词文本)。
                            let names = tracksFoundNoLyrics.map { sourceDisplayName($0.source) }
                                .joined(separator: "、")
                            Text(String(format: L10n.t("%@ 已匹配到该曲目，无歌词文本"), names))
                        } else if !allUnreachable {
                            Text(String(format: L10n.plural("其余 %@ 个源未返回候选", count: otherCount), "\(otherCount)"))
                        }
                    }
                } actions: {
                    Button(L10n.t("重试")) { Task { await load() } }
                        .settingsGlassButtons()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if instrumental {
                // 排在"无法连接任何歌词源"之后、笼统兜底之前:这是比"真没搜到"更确定的结论——
                // 至少一个源明确断言过"这首歌没有词"(见 instrumental 声明处注释),不是
                // 各源都交白卷说不出理由,不该跟那种情况共用同一句轻描淡写的"没找到"。
                // 文案复用「重新自动匹配」toast 三分支(LyricsManagerView.swift)已经在用的
                // 同一条 L10n key,同一个结论在两处别各写一套措辞。
                ContentUnavailableView {
                    Label(L10n.t("纯音乐"), systemImage: "waveform")
                } description: {
                    Text(L10n.t("有歌词源将这首歌曲标记为纯音乐，无可用的候选歌词"))
                } actions: {
                    markInstrumentalAction
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !tracksFoundNoLyrics.isEmpty {
                // 排在「纯音乐」之后、笼统兜底之前:有源匹配到了这首歌、只是平台上没有歌词文本(见 tracksFoundNoLyrics)。
                // 命中的那几个源可以把话说死,其余源只说「未返回候选」,别替它们下「没收录这首歌」的判断(口径同「歌词源
                // 可用情况」)。标题给结论、正文给标签-值对,不写成句子,也不写「过一阵会补上词」这类无法保证的建议。
                let sources = tracksFoundNoLyrics.map { sourceDisplayName($0.source) }
                    .joined(separator: "、")
                let otherCount = max(0, sourcesTotal - tracksFoundNoLyrics.count)
                ContentUnavailableView {
                    Label(L10n.t("已匹配曲目 · 无歌词文本"), systemImage: "music.note.list")
                } description: {
                    // 用 Grid,别写死标签列宽:三种语言的标签长短不一。gridColumnAlignment 设在第一行、作用于整列。
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
                        GridRow {
                            Text(L10n.t("已匹配，无歌词"))
                                .foregroundStyle(.tertiary)
                                .gridColumnAlignment(.trailing)
                            Text(sources)
                        }
                        if otherCount > 0 {
                            GridRow {
                                Text(L10n.t("未返回候选"))
                                    .foregroundStyle(.tertiary)
                                Text(String(format: L10n.plural("其余 %@ 个源", count: otherCount), "\(otherCount)"))
                            }
                        }
                    }
                    .padding(.top, 2)
                } actions: {
                    HStack {
                        // 跟侧栏那颗按钮同名:说的是同一件事,不该一个叫"重试"、一个叫"重新搜索"。
                        Button(L10n.t("重新搜索")) { Task { await load() } }
                        markInstrumentalAction
                    }
                    .settingsGlassButtons()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label(L10n.t("已启用的歌词源均未找到可用的候选"), systemImage: "text.badge.xmark")
                } description: {
                    Text(L10n.t("可重新搜索，或从本地文件导入歌词"))
                } actions: {
                    HStack {
                        Button(L10n.t("重新搜索")) { Task { await load() } }
                        Button(L10n.t("导入文件…")) { chooseImportFiles() }
                    }
                    .settingsGlassButtons()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if let c = previewedCandidate {
            previewPane(c)
        }
    }

    // 歌名、歌手、专辑一个字都不截、不封顶行数:同名候选之间往往只有尾巴上的版本信息(「(Remaster)」「feat. …」)分得出来。
    // 行高从别处省:封面 32pt,歌手和专辑并成一段接着排,标签只画图标(`characteristicIcons`)、跟分数排同一行。见 11 章决策 174。
    private func candidateRow(_ c: LyricsSearchService.Candidate) -> some View {
        let isSelected = c.id == previewedCandidate?.id
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        // 不换行空格:折行时「·」跟着歌手留在上一行,不落到下一行行首。
        let byline = [c.artist, c.album].filter { !$0.isEmpty }.joined(separator: "\u{00A0}· ")
        return HStack(alignment: .top, spacing: 8) {
            coverThumbnail(c.coverURL, size: 32, cornerRadius: 7)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if !c.title.isEmpty {
                        Text(c.title)
                            .font(.body.weight(.medium))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    // 来源标钉在歌名那一行的右端,各行右缘对齐。`fixedSize()`:不钉住 SwiftUI 会先压它(「网易云音乐」折两行、
                    // 长的英文来源名截出省略号),宁可让歌名换行。
                    sourceBadge(c.source, link: LyricsSourceLink.url(source: c.source, stored: c.sourceURL))
                        .font(.caption2)
                        .fixedSize()
                }
                if !byline.isEmpty {
                    Text(byline)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                WrapLayout(horizontalSpacing: 6, verticalSpacing: 2, rowAlignment: .leading) {
                    metaLine(c, font: .caption2)
                    characteristicIcons(c, isCurrent: isCurrentCandidate(c),
                                        duplicate: c.isStored || c.isImported ? nil : duplicates[c.source])
                }
                .padding(.top, 1)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .settingsHoverRow(cornerRadius: 13, inset: 0)
        .background(shape.fill(isSelected ? Color.accentColor.opacity(0.15) : Color.clear))
        .contentShape(shape)
        .modifier(rowDiffNote(c, isSelected: isSelected))
        // 整行可点;分数旁的问号自己接点击(QuickHelpLabel),子视图的手势先于这里。
        .onTapGesture { select(c.id) }
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    /// 候选行的标签:只画图标,名字(和预览那排标签的悬停说明)放在悬停气泡和无障碍标签里。哪几个、什么顺序、什么颜色
    /// 跟预览里那排 `characteristicBadges` 一一对应,改一边记得改另一边。
    private func characteristicIcons(_ c: LyricsSearchService.Candidate, isCurrent: Bool,
                                     duplicate: LyricsCandidateDuplicates.Match?) -> some View {
        HStack(spacing: 5) {
            if c.isPlainTextOnly {
                characteristicIcon(L10n.t("无时间戳"), "exclamationmark.triangle.fill", .orange)
            }
            if c.hasWordTiming {
                characteristicIcon(L10n.t("逐字时间轴"), "text.word.spacing", LyricsFeatureTint.wordTiming)
            }
            if c.hasTranslation {
                characteristicIcon(L10n.t("译文"), "character.book.closed", LyricsFeatureTint.translation)
            }
            if c.hasRomanization {
                characteristicIcon(L10n.t("自带读音"), "textformat.abc", LyricsFeatureTint.romanization,
                                   note: Self.sourceRomanizationNote, latinIcon: true)
            }
            if let duplicate {
                characteristicIcon(
                    String(format: duplicate.sameTimeline ? L10n.t("歌词内容与 %@ 相同") : L10n.t("歌词文字与 %@ 相同"),
                           sourceDisplayName(duplicate.anchor)),
                    "equal.circle", .secondary,
                    note: duplicate.sameTimeline
                        ? L10n.t("歌词文字和每行时间均相同（未比较逐字时间和译文）；该候选仍可能包含其他来源没有的逐字时间轴或译文")
                        : L10n.t("歌词文字相同，每行时间不同；该候选仍可能包含其他来源没有的逐字时间轴或译文"))
            }
            if isCurrent, let text = effectiveCurrentPick.badgeText {
                characteristicIcon(text, effectiveCurrentPick.badgeIcon, LyricsFeatureTint.manualPick,
                                   note: effectiveCurrentPick.badgeHelp)
            }
            if isCurrent {
                characteristicIcon(L10n.t("当前使用"), "checkmark.seal.fill", .accentColor)
            }
        }
        .font(.caption)
        .fixedSize()
    }

    /// latinIcon:图标必须画成拉丁字母才说得通(「读音」),理由见 LatinIconLabel。
    private func characteristicIcon(
        _ name: String, _ icon: String, _ tint: Color, note: String? = nil, latinIcon: Bool = false
    ) -> some View {
        Group {
            if latinIcon {
                Image(systemName: icon).environment(\.locale, Locale(identifier: "en"))
            } else {
                Image(systemName: icon)
            }
        }
        .foregroundStyle(tint)
        .hoverNote(note.map { name + "\n" + $0 } ?? name)
        .accessibilityLabel(name)
    }

    /// 这首歌眼下实际生效的来源:本次面板里采纳过就是刚采纳的那条,否则是打开时的快照。
    private var effectiveCurrentSource: String? { appliedSource ?? host.source }
    /// 跟 effectiveCurrentSource 配对:采纳过就是刚采纳那条的指纹,否则是打开时调用方算的。
    private var effectiveCurrentFingerprint: String? { appliedSource != nil ? appliedFingerprint : host.fingerprint }
    /// 跟 effectiveCurrentSource 配对:「当前使用」那条是不是手动选定的。
    private var effectiveCurrentPick: ManualPickLock.Mark { appliedSource != nil ? appliedPick : host.pick }

    private func isCurrentCandidate(_ c: LyricsSearchService.Candidate) -> Bool {
        // 标成纯音乐时这首没有在用的歌词。
        guard !markedInstrumental else { return false }
        return LyricsCandidateDuplicates.isCurrent(
            candidateSource: c.source, candidateFingerprint: c.fingerprint,
            currentSource: effectiveCurrentSource, currentFingerprint: effectiveCurrentFingerprint)
    }

    /// source → 排在它前面、跟它一样的那个源(LyricsCandidateDuplicates.firstMatches)。按显示出来的行比、时间差
    /// 0.5 秒以内算一样,跟对照说「逐句一致」同一个标准(`displaySignature`)。每一行候选、侧栏分组都要读它,一次 body
    /// 要读十几次:按 candidatesRevision 算一次,这一批候选没换就直接用上一次的结果。
    private var duplicates: [String: LyricsCandidateDuplicates.Match] {
        displaySignatures.duplicates(of: candidates, revision: candidatesRevision)
    }

    /// 每条候选按显示出来的行算的比对签名(要过一遍播放引擎),按候选内容缓存;外加整批候选的 duplicates,按修订号缓存。
    /// 换一批候选时签名缓存只留这一批还用得着的,面板开着跨很多首歌也不会一直涨。
    private final class DisplaySignatureMemo {
        private var cache: [String: (fingerprint: String, timeline: [[Int]])] = [:]
        private var duplicatesRevision: Int?
        private var duplicatesValue: [String: LyricsCandidateDuplicates.Match] = [:]

        func duplicates(of candidates: [LyricsSearchService.Candidate], revision: Int) -> [String: LyricsCandidateDuplicates.Match] {
            if duplicatesRevision == revision { return duplicatesValue }
            var used = Set<String>()
            let value = LyricsCandidateDuplicates.firstMatches(
                candidates.map { c in
                    let key = Self.key(c)
                    used.insert(key)
                    let signature = signature(c, key: key)
                    return (source: c.source, fingerprint: signature.fingerprint, timeline: signature.timeline)
                },
                toleranceMs: LyricsCandidateComparison.retimeThresholdMs)
            cache = cache.filter { used.contains($0.key) }
            duplicatesRevision = revision
            duplicatesValue = value
            return value
        }

        private static func key(_ c: LyricsSearchService.Candidate) -> String {
            "\(c.id)|\(c.title)|\(c.artist)|\(LyricsSearchSheet.byteHash(c.lyrics))|\(LyricsSearchSheet.byteHash(c.lyricsYRC))"
        }

        private func signature(_ c: LyricsSearchService.Candidate, key: String) -> (fingerprint: String, timeline: [[Int]]) {
            if let hit = cache[key] { return hit }
            let rows = LyricsPreviewText.rows(lyrics: c.lyrics, yrc: c.lyricsYRC, translation: "", title: c.title, artist: c.artist)
            let embedded = LRCParser.parseOffsetMs(c.lyrics)
            let signature = LyricsCandidateDuplicates.displaySignature(
                rows, embeddedOffsetMs: embedded != 0 ? embedded : LRCParser.parseOffsetMs(c.lyricsYRC))
            cache[key] = signature
            return signature
        }
    }

    /// 这一行跟当前使用的对照结论,只在悬停这张卡片时弹出(见 11 章决策 200)。这一行就是当前使用、没有当前使用时没有。
    private func rowDiffNote(_ c: LyricsSearchService.Candidate, isSelected: Bool) -> CandidateRowDiffNote {
        let key = !isCurrentCandidate(c) && !LyricsSearchService.debugRowDiffOff
            ? currentShown.map { CandidateRowDiffStore.resultKey(c, current: $0) } : nil
        return CandidateRowDiffNote(store: rowDiffs, key: key, popsUp: !isSelected)
    }

    private func applyButtonTitle(for c: LyricsSearchService.Candidate) -> String {
        if applyingSource == c.source { return L10n.t("正在采用…") }
        // 纯文本那条采纳后不会跟播放逐字 / 逐行同步,按钮文案说清楚。
        return c.isPlainTextOnly ? L10n.t("采用为静态文本") : L10n.t("采用此候选")
    }

    /// 「采用此候选」的整条流程(等调用方写完再收尾,而不是 `onApply(c); dismiss`
    /// 一把关掉——那样写盘在背后跑、面板上什么反馈都没有):
    /// ① 防重入 —— 写盘 + 排引擎重启在飞时不再叠一笔,按钮禁用、文案变「正在采用…」;
    /// ② 等待期间换了歌(小窗再按一次热键会换 context)这一笔写的是上一首,不挪徽标、不回声;
    /// ③ 成功 → `appliedSource` 挪「当前使用」徽标,标题栏给一条回声、不关窗、不重搜 —— 候选本来就在,
    ///    边听边换词时点即切。
    private func apply(_ c: LyricsSearchService.Candidate) async {
        guard applyingSource == nil, !autoMatching else { return }
        // 比 @State 里的代数,不比 searchSubject:这个方法跑在按钮闭包捕获的那份视图副本上,副本的 let 属性
        // 永远是旧值,前后比较恒等;@State 读的是共享存储,换了歌(onChange(of: searchSubject))这里看得见。
        let subject = subjectGeneration
        var before = undoBaseline
        applyingSource = c.source
        let outcome = await onApply(c)
        let saved = outcome.saved
        applyingSource = nil
        guard subject == subjectGeneration else { return }
        if saved {
            TelemetryActivity.shared.noteAction(.lyricsPicked)
            appliedSource = c.source
            appliedFingerprint = c.fingerprint
            // 跟宿主 onApply 的写法对上:仅纯文本走 savePlainTextEdit、不留选定指纹;导入的文件和开着「锁定手选歌词」时锁定。
            appliedPick = c.isPlainTextOnly ? .none
                : c.isImported || AppSettings.shared.manualPickLocksLyrics ? .pickedLocked : .picked
            if !c.isImported, !c.isStored { keptCurrentHit = c }
            autoMatchLine = nil
            // 存进歌词时引擎顺带撤掉纯音乐标记(enrichedit.go 的 save_edit / save_plain_text)。
            instrumentalOverride = false
            // 导入的那条挪进「当前使用」:宿主重读缓存之前先按刚存进去的这份摆着,宿主一重读就换成缓存里那一版。
            if c.isImported {
                var stored = c
                stored.isStored = true
                storedCandidate = stored
                importedCandidate = nil
                selectedSource = stored.id
            }
        }
        if saved {
            let name = sourceDisplayName(c.source)
            if let id = outcome.undoID {
                before.id = id
                pendingUndo = before
            }
            showApplyFeedback(String(format: L10n.t("已采用 %@ 的歌词"), name), ok: true, undoable: outcome.undoID != nil)
        } else {
            showApplyFeedback(L10n.t("保存失败，请重试"), ok: false)
        }
    }

    /// 记那一笔之前面板上实际显示的「当前使用」(宿主给的或刚采纳的),撤销时原样摆回,不等宿主重读缓存;没有当前使用记成空串。
    private var undoBaseline: PendingUndo {
        PendingUndo(id: "", appliedSource: effectiveCurrentSource ?? "", appliedFingerprint: effectiveCurrentFingerprint,
                    appliedPick: effectiveCurrentPick, instrumentalOverride: instrumentalOverride,
                    storedCandidate: storedCandidate,
                    keptCurrentHit: currentShown.flatMap { $0.isStored || $0.isImported ? nil : $0 } ?? keptCurrentHit,
                    importedCandidate: importedCandidate,
                    selectedSource: selectedSource)
    }

    /// 「撤销」:引擎核对这首在那一笔之后没被动过,原样放回(见 11 章决策 177、178)。成功后「当前使用」、纯音乐标记、
    /// 导入的那条摆回那一笔之前的样子,撤的是重新匹配就收掉结论;失败说一句原因。等待期间换了歌就不动面板。
    private func undoApply() async {
        guard let pending = pendingUndo, !undoing, applyingSource == nil, !autoMatching else { return }
        let subject = subjectGeneration
        undoing = true
        let result = await onUndo(pending.id)
        undoing = false
        guard subject == subjectGeneration else { return }
        pendingUndo = nil
        guard result.ok else {
            showApplyFeedback(LyricsEditUndo.failureText(result), ok: false)
            return
        }
        if pending.autoMatch { autoMatchLine = nil }
        appliedSource = pending.appliedSource
        appliedFingerprint = pending.appliedFingerprint
        appliedPick = pending.appliedPick
        instrumentalOverride = pending.instrumentalOverride
        storedCandidate = pending.storedCandidate
        keptCurrentHit = pending.keptCurrentHit
        importedCandidate = pending.importedCandidate
        if let selected = pending.selectedSource { selectedSource = selected }
        showApplyFeedback(L10n.t("已撤销"), ok: true)
    }

    /// 「导入文件…」:选歌词文件,可多选(同名的译文 `.tr.lrc`、读音 `.roma.lrc` 一起选上就一起配上)。
    private func chooseImportFiles() {
        guard !importing else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = LyricsSearchService.importExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.prompt = L10n.t("导入")
        panel.message = L10n.t("选择歌词文件，可同时选择同名的译文、读音文件")
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { await importFiles(urls) }
    }

    /// 别处要这个窗口导入的文件(`AppActions.requestLyricsImport`):给的是这一首(或没指定哪一首)才取走,文件列表为空就弹选文件框。
    private func takePendingImport() {
        guard let pending = AppActions.shared.pendingLyricsImport else { return }
        guard Date().timeIntervalSince(pending.at) < 60 else {
            AppActions.shared.pendingLyricsImport = nil
            return
        }
        guard pending.key == nil || pending.key == songKey else { return }
        AppActions.shared.pendingLyricsImport = nil
        if pending.urls.isEmpty {
            // 不在视图更新的当口弹模态框;下一拍别走主队列块,面板开着期间主队列会停摆。
            NestedLoopLaunch.nextTurn { chooseImportFiles() }
        } else {
            Task { await importFiles(pending.urls) }
        }
    }

    /// 交引擎认格式、拆好,做成一条候选摆进「导入的歌词」并选中;没认出来在标题行说原因。等待期间换了歌就不摆。
    private func importFiles(_ urls: [URL]) async {
        guard !urls.isEmpty, !importing else { return }
        let subject = subjectGeneration
        importing = true
        let result = await LyricsSearchService.shared.parseImportedFiles(urls)
        importing = false
        guard subject == subjectGeneration else { return }
        guard let candidate = result.candidate else {
            showApplyFeedback(Self.importErrorText(result.error ?? .unrecognized), ok: false)
            return
        }
        importedCandidate = candidate
        selectedSource = candidate.id
        userPickedSource = true
        if !result.ignored.isEmpty {
            showApplyFeedback(String(format: L10n.plural("已导入，另有 %@ 个文件未使用", count: result.ignored.count),
                                     "\(result.ignored.count)"), ok: true)
        }
    }

    private static func importErrorText(_ error: LyricsSearchService.ImportError) -> String {
        switch error {
        case .empty, .unreadable: L10n.t("无法读取所选文件")
        case .unrecognized: L10n.t("未能识别歌词内容")
        case .tooLarge: L10n.t("文件过大，无法导入")
        case .failed: L10n.t("导入失败，请重试")
        }
    }

    /// 标题行左半边(标题、回声)加两颗按钮,`detailToolbar` 按放不放得下挑一档。回声的理想宽度记 0:它不参与
    /// 「放不放得下」的判断,占剩下的地方,太长就自己截断,不会把按钮挤成图标。按钮(连「关闭」)都按完整宽度排
    /// (`fixedSize`):不然同一行里那块可伸缩的回声区会跟它们平分宽度,先把按钮压成「重新自动…」,`ViewThatFits`
    /// 量出来的「放得下」也就跟实际排出来的对不上。
    private func toolbarRow(showsTitle: Bool, iconOnly: Bool) -> some View {
        HStack(spacing: 8) {
            if showsTitle {
                Text(L10n.t("搜索候选歌词"))
                    .font(.headline)
                    .fixedSize()
            }
            ZStack(alignment: .leading) {
                applyFeedbackView
            }
            .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
            autoMatchButton(iconOnly: iconOnly)
            instrumentalButton(iconOnly: iconOnly)
            moreMenuButton
        }
    }

    /// 右上角「⋯」:不常用的「导入文件…」收在这里,样式同歌词管理详情页那颗(11 章决策 68)。把文件拖进窗口也能导入。
    private var moreMenuButton: some View {
        Menu {
            Button { chooseImportFiles() } label: {
                // 菜单里的 Label 默认不画图标,要声明图标和文字都要。
                Label(L10n.t("导入文件…"), systemImage: "square.and.arrow.down").labelStyle(.titleAndIcon)
            }
            .disabled(importing)
        } label: {
            Text(Image(systemName: "ellipsis"))
        }
        .menuIndicator(.hidden)
        .settingsGlassMenu(help: L10n.t("更多"))
        .fixedSize()
        .accessibilityLabel(L10n.t("更多"))
    }

    /// 标题行按钮的标签:`iconOnly` 时只留图标(标题仍是无障碍标签)。
    @ViewBuilder
    private func toolbarLabel(_ title: String, systemImage: String, iconOnly: Bool) -> some View {
        if iconOnly {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
        } else {
            Label(title, systemImage: systemImage)
        }
    }

    /// 右侧标题行里标 / 撤「纯音乐」的按钮:图标 + 文字,文字写的是点下去会做什么;标没标上由下面的 `instrumentalBanner` 说。
    /// 标上之后这首按纯音乐处理:各处不显示歌词,也不再自动搜歌词;歌词留在缓存里,撤掉就回来。有没有搜到候选都在:
    /// 没搜到不等于纯音乐,标不标由用户定。图标跟歌词管理详情页那对按钮同一组(pianokeys / pianokeys.inverse)。
    private func instrumentalButton(iconOnly: Bool) -> some View {
        Button {
            let value = !markedInstrumental
            Task { await setInstrumental(value) }
        } label: {
            toolbarLabel(markedInstrumental ? L10n.t("取消纯音乐标记") : L10n.t("标为纯音乐"),
                         systemImage: markedInstrumental ? "pianokeys.inverse" : "pianokeys", iconOnly: iconOnly)
        }
        .help(markedInstrumental
              ? L10n.t("取消「纯音乐」标记：已有歌词的恢复显示，无歌词的重新加入自动匹配队列")
              : L10n.t("按纯音乐处理：不显示歌词，也不自动搜索；原有歌词将保留，取消标记即可恢复"))
        .disabled(settingInstrumental || applyingSource != nil || autoMatching)
        .settingsGlassButtons()
        .fixedSize()
    }

    /// 右侧标题行里的「重新自动匹配」:交给引擎按设置里的「匹配算法」重挑一份,不用自己从列表里挑。图标、文案、
    /// 悬停说明跟歌词管理那颗一样(文案不写「智能」,理由见那边)。
    private func autoMatchButton(iconOnly: Bool) -> some View {
        Button {
            Task { await runAutoMatch() }
        } label: {
            toolbarLabel(L10n.t("重新自动匹配"), systemImage: "wand.and.stars", iconOnly: iconOnly)
        }
        .help(L10n.t("重新联网匹配，直接采用算法选出的结果，依据设置中的「匹配算法」"))
        .disabled(autoMatching || rematchActivity.isRunning || applyingSource != nil || settingInstrumental)
        .settingsGlassButtons()
        .fixedSize()
    }

    /// 标题行下面那一行:自动匹配跑着时是进度,跑完是结论(说法和颜色同歌词管理详情页那一行)。
    @ViewBuilder
    private var autoMatchStatus: some View {
        if autoMatching {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(autoMatchTotal > 0
                     ? String(format: L10n.t("正在重新匹配…（%1$@/%2$@）"), "\(autoMatchDone)", "\(autoMatchTotal)")
                     : L10n.t("正在重新匹配…"))
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 24)
            .padding(.bottom, 10)
        } else if let line = autoMatchLine {
            HStack(spacing: 8) {
                Label(LyricsRematchRunner.text(line), systemImage: LyricsRematchRunner.icon(line.tone))
                    .font(.callout)
                    .foregroundStyle(LyricsRematchRunner.tint(line.tone))
                    .fixedSize(horizontal: false, vertical: true)
                if pendingUndo?.autoMatch == true {
                    LyricsEditUndoButton(disabled: undoing || applyingSource != nil || autoMatching) {
                        Task { await undoApply() }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 10)
        }
    }

    /// 「重新自动匹配」的整条流程:等宿主跑完一轮(进度经回调写进来)。窗口留着、挂结论,改写了歌词时「当前使用」随宿主
    /// 重读挪过去,用户可以接着自己挑。等待期间换了歌,这一轮的结论不挂。
    private func runAutoMatch() async {
        guard !autoMatching, !rematchActivity.isRunning, applyingSource == nil, !settingInstrumental else { return }
        let subject = subjectGeneration
        var before = undoBaseline
        autoMatching = true
        autoMatchLine = nil
        pendingUndo = nil
        autoMatchDone = 0
        autoMatchTotal = 0
        let outcome = await onAutoMatch { sourcesDone, sourcesTotal in
            guard subject == subjectGeneration else { return }
            autoMatchDone = sourcesDone
            autoMatchTotal = sourcesTotal
        }
        guard subject == subjectGeneration else { return }
        autoMatching = false
        guard let outcome else { return }
        autoMatchLine = outcome.line
        // 结论那一行留着,「撤销」只停 offerSeconds;之后有别的回声、换歌、关窗同样作废。
        guard let id = outcome.undoID else { return }
        before.id = id
        before.autoMatch = true
        pendingUndo = before
        Task {
            try? await Task.sleep(for: .seconds(LyricsEditUndo.offerSeconds))
            if pendingUndo?.id == id, !undoing { pendingUndo = nil }
        }
    }

    /// 打开时正在放的就是这首、之后换了歌:标题行下面一行说现在放的是哪首,「搜这首」改搜它。窗口本身不跟着换歌
    /// (11 章决策 86、90)。从歌词管理按另一首开的、一直没放过这首的,不出这一行。见 11 章决策 174。
    @ViewBuilder
    private var nowPlayingBanner: some View {
        if playedWhileOpen, !isSongPlaying, let playing = nowPlaying.displayText {
            HStack(spacing: 8) {
                Image(systemName: "music.note")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(String(format: L10n.t("正在播放：%@"), playing))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(playing)
                Spacer(minLength: 8)
                Button(L10n.t("搜这首")) {
                    AppActions.shared.retargetLyricsSearchToNowPlaying()
                }
                .controlSize(.small)
                .settingsGlassButtons()
                .fixedSize()
            }
            .font(.callout)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 24)
            .padding(.bottom, 10)
            .transition(.opacity)
        }
    }

    /// 标成纯音乐时挂在右侧标题行下面的说明条:标没标上一眼看得出,也说清这时采用候选会怎样。卡片样式同歌词管理的
    /// `wordTimingHint`。
    @ViewBuilder
    private var instrumentalBanner: some View {
        if markedInstrumental {
            Label(L10n.t("已标为纯音乐：不显示歌词，也不自动搜索。采用任一候选将取消标记"),
                  systemImage: "pianokeys.inverse")
                .font(.callout)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.blue.opacity(0.18)))
                .padding(.horizontal, 24)
                .padding(.bottom, 10)
                .transition(.opacity)
        }
    }

    /// 空状态里的「标为纯音乐」:有源说这首是纯音乐、或者匹配到了曲目却没有歌词文本,用户多半就在这里拍板。
    /// 已经标上就不给(标题栏下面的说明条在说)。
    @ViewBuilder
    private var markInstrumentalAction: some View {
        if !markedInstrumental {
            Button {
                Task { await setInstrumental(true) }
            } label: {
                Label(L10n.t("标为纯音乐"), systemImage: "pianokeys")
            }
            .disabled(settingInstrumental || applyingSource != nil || autoMatching)
            .settingsGlassButtons()
        }
    }

    /// 写回纯音乐标记,等调用方落盘再收尾。等待期间换了歌(小窗再点一次会换 context)这一笔写的是上一首,
    /// 不改面板上的标记、不回声。
    private func setInstrumental(_ value: Bool) async {
        guard !settingInstrumental, !autoMatching else { return }
        let subject = subjectGeneration
        settingInstrumental = true
        let saved = await onSetInstrumental(value)
        settingInstrumental = false
        guard subject == subjectGeneration else { return }
        if saved {
            // 标上不回声,刚才那一笔的「撤销」照样作废(这首又被改过,引擎也会拒绝)。
            pendingUndo = nil
            instrumentalOverride = value
            // 标上时不回声:标题栏下面那条说明条说的就是这件事。撤掉时说明条收起,回一声。
            if !value {
                showApplyFeedback(L10n.t("已取消纯音乐标记"), ok: true)
            }
        } else {
            showApplyFeedback(L10n.t("保存失败，请重试"), ok: false)
        }
    }

    /// 回声 2.5 秒后自己消失;带「撤销」的停 `LyricsEditUndo.offerSeconds`,消失时「撤销」跟着作废。别的回声顶掉它时同样作废。
    /// 到点只收这条回声自己那一笔:这期间「重新自动匹配」挂上的撤销有自己的计时(见 11 章决策 182)。
    private func showApplyFeedback(_ text: String, ok: Bool, undoable: Bool = false) {
        applyFeedbackGeneration += 1
        let generation = applyFeedbackGeneration
        if !undoable { pendingUndo = nil }
        let ownUndo = pendingUndo?.id
        withAnimation { applyFeedback = ApplyFeedback(text: text, ok: ok, undoable: undoable) }
        Task {
            try? await Task.sleep(for: .seconds(undoable ? LyricsEditUndo.offerSeconds : 2.5))
            guard generation == applyFeedbackGeneration else { return }
            // 撤销在飞时等它收尾,由它换上自己的回声。
            guard !undoing else { return }
            if pendingUndo?.id == ownUndo { pendingUndo = nil }
            withAnimation { applyFeedback = nil }
        }
    }

    /// 右侧标题行里的回声:「已采用 X 的歌词」/「未能保存」,2.5 秒后自己消失。放标题行而不是另起一层
    /// toast 浮层:这个面板没有第二层浮层机制,标题后面那段本来就是空的,而且它跟「当前使用」徽标
    /// 的移动同一刻出现。
    @ViewBuilder
    private var applyFeedbackView: some View {
        if let applyFeedback {
            HStack(spacing: 8) {
                Label(applyFeedback.text,
                      systemImage: applyFeedback.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(applyFeedback.ok ? Color.secondary : Color.orange)
                    .lineLimit(1)
                if applyFeedback.undoable, let pending = pendingUndo, !pending.autoMatch {
                    LyricsEditUndoButton(disabled: undoing || applyingSource != nil || autoMatching) {
                        Task { await undoApply() }
                    }
                }
            }
            .padding(.leading, 8)
            .transition(.opacity)
        }
    }

    private func previewPane(_ c: LyricsSearchService.Candidate) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                coverThumbnail(c.coverURL, size: 76, cornerRadius: 12)
                    .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
                VStack(alignment: .leading, spacing: 3) {
                    candidateMatchInfo(c, titleFont: .title2.weight(.semibold), detailFont: .callout)
                    metaLine(c, font: .caption)
                        .padding(.top, 2)
                }
                Spacer(minLength: 12)
                // 选中的就是在用的那份时不画按钮:「当前使用」徽标已经说了(见 11 章决策 174)。正在采用的那条照画,「正在采用…」要看得见。
                if !isCurrentCandidate(c) || applyingSource == c.source {
                    // 纯文本那条写「采纳为静态文本」(applyButtonTitle):点下去之前按钮本身就说清楚,不只靠警示标签。
                    Button(applyButtonTitle(for: c)) {
                        Task { await apply(c) }
                    }
                    .controlSize(.large)
                    .settingsProminentGlassButton(tint: .accentColor)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help(L10n.t("快捷键：⌘↩"))
                    .disabled(applyingSource != nil || settingInstrumental || autoMatching)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 4)
            // 来源标在这一排里,不像列表那样钉在右上角:这里永远只有一条候选,没有要对齐的对象;这一行的右上角又被
            // 「采用此候选」这颗主按钮占着,塞个胶囊进去只会跟它抢视线。
            characteristicBadges(c, source: c.source, isCurrent: isCurrentCandidate(c),
                                 duplicate: c.isStored || c.isImported ? nil : duplicates[c.source])
                .padding(.horizontal, 24)
                .padding(.top, 12)
            if c.isPlainTextOnly {
                Label(
                    L10n.t("这份歌词无时间戳，采用后仅在「歌词窗口」中作为静态文字显示，不会随播放逐字 / 逐行高亮"),
                    systemImage: "info.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 24)
                .padding(.top, 8)
            }
            let rows = previewMemo.rows(withStoredKana(c), scripts: LocalPlaybackSource.shared.romanizationScripts,
                                        reading: LocalPlaybackSource.shared.japaneseReading)
            let comparison = comparison(c, rows: rows)
            if let comparison {
                comparisonSummary(comparison)
                    .padding(.horizontal, 24)
                    .padding(.top, 8)
            }
            if rows.timed {
                previewControls(rows)
                    .padding(.horizontal, 24)
                    .padding(.top, 12)
            }
            let sideBySide = comparison != nil && previewIsWide
            if sideBySide, let current = comparison?.current {
                LyricsCompareHeader(candidateSource: c.source, currentSource: current.source)
                    .padding(.horizontal, 24)
                    .padding(.top, 12)
            }
            lyricsPreview(c, rows: rows, comparison: sideBySide ? comparison : nil)
            if let credit = c.credit {
                LyricsCreditView(credit: credit)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 8)
            }
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
            // 带回差:宽度停在阈值附近时不在并排和单栏之间来回切。
            let wide = LayoutHysteresis.isWide(width: width, wasWide: previewIsWide, threshold: Self.compareMinWidth)
            if wide != previewIsWide { previewIsWide = wide }
        }
    }

    /// 右边预览栏宽到这么多,对照才并排摆(时间、两栏歌词、时间差);窄了只留上面那句对照小结。
    private static let compareMinWidth: CGFloat = 900

    /// 选中的这条跟当前使用那份的逐句对照。选中的就是当前使用的、没有当前使用的、两边有一边没时间戳时没有。
    private struct Comparison {
        let current: LyricsSearchService.Candidate
        let currentRows: PreviewRows
        let pairs: [LyricsCandidateComparison.Pair]
        let digest: LyricsCandidateComparison.RowDigest
        /// 逐句那一列标的时间差,跟小结同一个整体差。
        let lineDeltas: [Int?]
    }

    private func comparison(_ c: LyricsSearchService.Candidate, rows: PreviewRows) -> Comparison? {
        guard !isCurrentCandidate(c), let current = currentShown, rows.timed else { return nil }
        let currentRows = currentPreviewMemo.rows(current, scripts: LocalPlaybackSource.shared.romanizationScripts,
                                                  reading: LocalPlaybackSource.shared.japaneseReading)
        guard currentRows.timed else { return nil }
        let candidateLines = LyricsCandidateComparison.lines(rows.plain, embeddedOffsetMs: rows.embeddedOffsetMs)
        let currentLines = LyricsCandidateComparison.lines(currentRows.plain, embeddedOffsetMs: currentRows.embeddedOffsetMs)
        let aligned = comparisonMemo.aligned(
            // 指纹只看词不看时间:词和行数不变、只是时间轴变了(引擎重挂时间轴、同一个源换了一条录音)时,
            // 两份正文和逐字轨的哈希也要并进来(行首时间取自播放用的那份),不然「时间相差」的计数和对齐还是旧的。
            key: [c.id, c.fingerprint, current.id, current.fingerprint,
                  String(Self.byteHash(c.lyrics)), String(Self.byteHash(current.lyrics)),
                  String(Self.byteHash(c.lyricsYRC)), String(Self.byteHash(current.lyricsYRC)),
                  String(rows.embeddedOffsetMs), String(currentRows.embeddedOffsetMs),
                  String(rows.plain.count), String(currentRows.plain.count)].joined(separator: "|")
        ) {
            let pairs = LyricsCandidateComparison.align(candidate: candidateLines, current: currentLines)
            let digest = LyricsCandidateComparison.rowDigest(pairs, candidate: candidateLines, current: currentLines)
            return .init(pairs: pairs, digest: digest,
                         lineDeltas: LyricsCandidateComparison.lineDeltas(pairs, candidate: candidateLines, current: currentLines,
                                                                          overallShiftMs: digest.overallShiftMs))
        }
        return Comparison(current: current, currentRows: currentRows, pairs: aligned.pairs,
                          digest: aligned.digest, lineDeltas: aligned.lineDeltas)
    }

    /// 并排对照时交给预览的行、对照格、对照栏时间。两边的行和对齐结果都没变时交回同一份数组:搜索小窗哪个状态一变整个
    /// body 就重算,每次现拼一份的话预览要逐格比内容才知道没变(见 11 章决策 196)。
    private final class CompareCellsMemo {
        private var own: [LyricsPreviewRow] = []
        private var other: [LyricsPreviewRow] = []
        private var pairs: [LyricsCandidateComparison.Pair] = []
        private var deltas: [Int?] = []
        private var cached: (rows: [LyricsPreviewRow], cells: [LyricsCompareCell], times: [Int?])?

        func build(own: [LyricsPreviewRow], other: [LyricsPreviewRow], pairs: [LyricsCandidateComparison.Pair], deltas: [Int?])
            -> (rows: [LyricsPreviewRow], cells: [LyricsCompareCell], times: [Int?]) {
            if let cached, own == self.own, other == self.other, pairs == self.pairs, deltas == self.deltas { return cached }
            let rows = pairs.map { pair in
                pair.candidate.map { own[$0] } ?? LyricsPreviewRow(timeMs: nil, text: "", translation: nil)
            }
            let cells = zip(pairs, deltas).map { pair, delta in
                LyricsCompareCell(currentRows: pair.current.map { other[$0] }, currentIndices: pair.current,
                                  kind: pair.kind, continuation: pair.continuation, deltaMs: delta,
                                  candidateMarks: pair.candidateMarks, currentMarks: pair.currentMarks)
            }
            let built = (rows: rows, cells: cells, times: other.map(\.timeMs))
            self.own = own
            self.other = other
            self.pairs = pairs
            self.deltas = deltas
            cached = built
            return built
        }
    }

    /// 只记最近一对。两份差得多时对齐一次要几十毫秒,面板每次刷新(搜索结果陆续到、在查询框里打字)都重算会卡
    /// (见 11 章决策 109)。
    private final class ComparisonMemo {
        struct Aligned {
            let pairs: [LyricsCandidateComparison.Pair]
            let digest: LyricsCandidateComparison.RowDigest
            let lineDeltas: [Int?]
        }

        private var cached: (key: String, value: Aligned)?

        func aligned(key: String, compute: () -> Aligned) -> Aligned {
            if let cached, cached.key == key { return cached.value }
            let value = compute()
            cached = (key, value)
            return value
        }
    }

    /// 候选列表每一行跟当前使用的对照结论(`LyricsCandidateComparison.rowDigest`)。对齐一对要几毫秒到几十毫秒(11 章决策 109),
    /// 不能在主线程算:放到后台一条接一条算,结果攒满 `flushInterval` 再一起交回(每交回一次各行那句小字重画一遍)。
    /// 按两边内容记:搜索结果陆续到时只算新来的;每份歌词解析出的句子也按内容记,当前使用换了只重做对齐。
    /// 只留这一批候选用得着的,面板开着跨很多首歌也不会一直涨。见 11 章决策 193。
    @MainActor
    final class CandidateRowDiffStore: ObservableObject {
        enum Result: Equatable, Sendable {
            case digest(LyricsCandidateComparison.RowDigest)
            case unavailable
        }

        /// 参与对照的一份歌词。`key` 只由决定对照结果的内容拼成(正文、译文影响挂靠、逐字轨影响行首时间和自带偏移、歌名歌手影响署名过滤)。
        struct Input: Sendable {
            let key: String
            let lyrics: String
            let translation: String
            let yrc: String
            let title: String
            let artist: String

            init(_ c: LyricsSearchService.Candidate) {
                lyrics = c.lyrics
                translation = c.lyricsTr
                yrc = c.lyricsYRC
                title = c.title
                artist = c.artist
                key = "\(LyricsSearchSheet.byteHash(c.lyrics))|\(LyricsSearchSheet.byteHash(c.lyricsTr))|"
                    + "\(LyricsSearchSheet.byteHash(c.lyricsYRC))|\(c.title)|\(c.artist)"
            }
        }

        @Published private(set) var results: [String: Result] = [:]
        /// 每份歌词参与对照的句子;不带时间戳的记空数组。
        private var lines: [String: [LyricsCandidateComparison.Line]] = [:]
        private static let flushInterval: Duration = .milliseconds(100)
        /// 每轮算完记一行用了多久(`row diffs: 算了几条/要算几条 of 这一批几条 in 墙钟 ms`),量候选多时的耗时用。
        private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "lyrics-search-rows")

        private static func ms(_ d: Duration) -> Int {
            Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000)
        }

        static func resultKey(_ c: LyricsSearchService.Candidate, current: LyricsSearchService.Candidate) -> String {
            resultKey(Input(c).key, Input(current).key)
        }

        /// 两份的 key 用单元分隔符连起来:歌名里可能有「#」「|」这类字。
        private static func resultKey(_ candidate: String, _ current: String) -> String { candidate + "\u{1F}" + current }

        func refresh(_ candidates: [LyricsSearchService.Candidate], current: LyricsSearchService.Candidate?) async {
            // 重新搜索那一轮刚开始列表是空的:这时不清,结果陆续回来时同一份内容直接用记下的。
            guard let current, !candidates.isEmpty else { return }
            let cur = Input(current)
            var seen = Set<String>()
            let inputs = candidates.map(Input.init).filter { seen.insert($0.key).inserted }
            let todo = inputs.filter { results[Self.resultKey($0.key, cur.key)] == nil }
            var pending: [String: Result] = [:]
            let started = ContinuousClock.now
            var lastFlush = started
            var done = 0
            var workerTotal: Duration = .zero
            var workerMax: Duration = .zero
            for input in todo {
                if Task.isCancelled { break }
                let known = (lines[input.key], lines[cur.key])
                let out = await Task.detached(priority: .utility) {
                    let t0 = ContinuousClock.now
                    let a = known.0 ?? Self.lines(input)
                    let b = known.1 ?? Self.lines(cur)
                    let result: Result = a.isEmpty || b.isEmpty ? .unavailable
                        : .digest(LyricsCandidateComparison.rowDigest(
                            LyricsCandidateComparison.align(candidate: a, current: b), candidate: a, current: b))
                    return (a, b, result, ContinuousClock.now - t0)
                }.value
                lines[input.key] = out.0
                lines[cur.key] = out.1
                pending[Self.resultKey(input.key, cur.key)] = out.2
                done += 1
                workerTotal += out.3
                workerMax = max(workerMax, out.3)
                if ContinuousClock.now - lastFlush >= Self.flushInterval {
                    results.merge(pending) { $1 }
                    pending = [:]
                    lastFlush = .now
                }
            }
            if !pending.isEmpty { results.merge(pending) { $1 } }
            if !todo.isEmpty {
                Self.logger.notice("row diffs: \(done, privacy: .public)/\(todo.count, privacy: .public) of \(inputs.count, privacy: .public) in \(Self.ms(ContinuousClock.now - started), privacy: .public) ms, worker total \(Self.ms(workerTotal), privacy: .public) ms, slowest \(Self.ms(workerMax), privacy: .public) ms")
            }
            // 换了一批被取消的这一轮不剪:新一轮可能已经并进了新候选的结果,拿旧一批的 key 剪会把它们删掉、
            // 新一轮又不再重算,那几行就一直停在「对照中」。剪留给新一轮做。
            guard !Task.isCancelled else { return }
            let keep = Set(inputs.map(\.key) + [cur.key])
            // 没删掉什么就不写回:每次写回各行的小字都要重画一遍。
            let kept = results.filter { keep.contains(String($0.key.prefix { $0 != "\u{1F}" })) }
            if kept.count != results.count { results = kept }
            lines = lines.filter { keep.contains($0.key) }
        }

        /// 同预览的 `PreviewRowsMemo`:走播放引擎取显示出来的行,自带偏移先看整行歌词、为 0 再看逐字。
        nonisolated private static func lines(_ input: Input) -> [LyricsCandidateComparison.Line] {
            let rows = LyricsPreviewText.rows(lyrics: input.lyrics, yrc: input.yrc, translation: input.translation,
                                              title: input.title, artist: input.artist)
            guard rows.contains(where: { $0.timeMs != nil }) else { return [] }
            let embedded = LRCParser.parseOffsetMs(input.lyrics)
            return LyricsCandidateComparison.lines(
                rows, embeddedOffsetMs: embedded != 0 ? embedded : LRCParser.parseOffsetMs(input.yrc))
        }
    }

    /// 「与当前使用相比：3 处文字不同、多 2 句和整体晚 0.42 秒」;词和时间都一样时说一致,只是分行不同时
    /// 也说一致、补一句分行不同。分行不同不算差别,有别的差别时不提。繁简写法不同也不算差别(不标字),但采用后
    /// 显示的字会变,一律提一句。时间轴整体错开时(rowDigest.overallShiftMs)只说一次「整体晚/早 X 秒」,
    /// 不把错开的每一块各算一处时间差;扣掉整体差后仍对不上的块(residualRetimed)接在后面说「另有 N 处时间相差超过 0.5 秒」
    /// ——跟候选卡片上的逐句标注(CandidateRowDiffNote.text)同一口径(见 11 章决策 211)。
    private func comparisonSummary(_ comparison: Comparison) -> some View {
        let d = comparison.digest
        let s = d.summary
        var parts: [String] = []
        if s.changed > 0 { parts.append(String(format: L10n.plural("%@ 处文字不同", count: s.changed), "\(s.changed)")) }
        if s.onlyCandidate > 0 { parts.append(String(format: L10n.plural("多 %@ 句", count: s.onlyCandidate), "\(s.onlyCandidate)")) }
        if s.onlyCurrent > 0 { parts.append(String(format: L10n.plural("少 %@ 句", count: s.onlyCurrent), "\(s.onlyCurrent)")) }
        if let shift = d.overallShiftMs {
            parts.append(String(format: shift < 0 ? L10n.t("整体早 %@ 秒") : L10n.t("整体晚 %@ 秒"),
                                LyricsCompareLayout.secondsText(shift)))
        }
        if d.overallShiftMs == nil, d.residualRetimed > 0 {
            parts.append(String(format: L10n.plural("%@ 处时间相差超过 0.5 秒", count: d.residualRetimed), "\(d.residualRetimed)"))
        }
        let text: String
        if parts.isEmpty {
            text = s.scriptVariants > 0 ? L10n.t("与当前使用的歌词文字一致，仅繁简写法不同")
                : s.resegmented > 0 ? L10n.t("与当前使用的歌词文字一致，仅分行不同")
                : L10n.t("与当前使用的歌词逐句一致")
        } else {
            if s.scriptVariants > 0 { parts.append(L10n.t("繁简写法不同")) }
            text = CandidateRowDiffNote.withResidual(String(format: L10n.t("与当前使用相比：%@"), L10n.list(parts)), d)
        }
        return Label(text, systemImage: parts.isEmpty ? "checkmark.circle" : "arrow.left.arrow.right")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// 正在放的就是面板里这首。
    private var isSongPlaying: Bool { nowPlaying.key == songKey }

    /// 原文 / 原文 + 译文 / 原文 + 读音(这条候选没有的那一档灰掉,悬停说为什么),正在放这首时再加「跟随播放」。
    /// 跟歌词管理详情页同一套零件;放不下时三选一换短档名、「跟随播放」折到下一行。
    private func previewControls(_ rows: PreviewRows) -> some View {
        SettingsFlowRow(spacing: 10, centersRowItems: true) {
            LyricsManagerModePicker(mode: $displayMode, shown: shownMode(rows),
                                    isAvailable: { isModeAvailable($0, rows) },
                                    unavailableHelp: { unavailableModeHelp($0, rows) })
            if isSongPlaying {
                LyricsManagerFollowButton(follow: $followPlayback)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func isModeAvailable(_ mode: LyricsManagerDisplayMode, _ rows: PreviewRows) -> Bool {
        switch mode {
        case .original: return true
        case .translation: return rows.hasTranslation
        case .romanization: return rows.hasRomanization
        }
    }

    /// 「自带读音」的悬停说明。
    private static var sourceRomanizationNote: String {
        L10n.t("歌词源自带的读音。无此标记的歌词也将按设置中的「标注读音的语言」自动标注")
    }

    private func unavailableModeHelp(_ mode: LyricsManagerDisplayMode, _ rows: PreviewRows) -> String {
        switch mode {
        case .original: return ""
        case .translation: return L10n.t("这条候选歌词无译文")
        case .romanization:
            if rows.romanizationOffInSettings { return L10n.t("这首歌曲的语言未在设置的「标注读音的语言」中开启") }
            return L10n.t("这条候选歌词无读音")
        }
    }

    private func shownMode(_ rows: PreviewRows) -> LyricsManagerDisplayMode {
        isModeAvailable(displayMode, rows) ? displayMode : .original
    }

    /// 预览正文:左边一列时间、右边正文,开着译文 / 读音时排在那一句下面。行取自 `LyricsPreviewText.rows`,
    /// 跟歌词窗口实际显示的是同一批行(署名过滤、多时间戳展开、译文挂靠都走播放引擎):有逐字歌词就是逐字那份的行,
    /// 时间列是采用之后真正换句的时间,对照两边都是这一份(见 11 章决策 221)。没有时间戳的纯文本候选不画时间列。采纳落盘的仍是
    /// 候选原始文本,这里只管看(边界见 LyricsPreviewText 头注)。
    ///
    /// 正在放的就是这首时,按这条候选自己的时间轴标出此刻唱到哪一句(`.ownTimeline`),不按在用那份歌词的当前句找字:
    /// 要比的正是各条候选的轴准不准,而在用的那份可能是错的、也可能没有。点时间从那一句播放。见 11 章决策 98。
    ///
    /// 并排对照时(`comparison` 非 nil)行按对齐结果排:左边是这条候选那一句(当前使用多出来的那句左边空着、没有时间),
    /// 右边是当前使用对上的那一句。当前句、跟随、逐字染色、点时间播放都照旧按左边这条候选的时间轴;右边那份按它自己的
    /// 时间轴另标当前句、逐字染色,两边谁先亮看得出哪份轴准。
    private func lyricsPreview(_ c: LyricsSearchService.Candidate, rows: PreviewRows,
                               comparison: Comparison? = nil) -> some View {
        let mode = shownMode(rows)
        let highlight = LyricsPreviewHighlight.ownTimeline(embeddedOffsetMs: rows.embeddedOffsetMs,
                                                           isCurrent: isCurrentCandidate(c))
        let playing = isSongPlaying && rows.timed
        let own = comparison == nil ? (mode == .romanization ? rows.romanized : rows.plain) : Self.rowsForMode(mode, rows)
        var shown = own
        var cells: [LyricsCompareCell]?
        var compareTimes: [Int?] = []
        if let comparison {
            let built = compareCellsMemo.build(own: own, other: Self.rowsForMode(mode, comparison.currentRows),
                                               pairs: comparison.pairs, deltas: comparison.lineDeltas)
            shown = built.rows
            cells = built.cells
            compareTimes = built.times
        }
        return LyricsManagerPreviewList(
            rows: shown,
            mode: mode,
            isNowPlaying: playing,
            follow: $followPlayback,
            canSeek: playing && PlaybackCoordinator.shared.acceptsSeek,
            onSeek: { ms in PlaybackCoordinator.shared.seek(toLyricsMs: ms, totalOffsetMs: highlight.seekOffsetMs) },
            highlight: highlight,
            showsTimeColumn: rows.timed,
            horizontalInset: 24,
            compare: cells,
            compareTimes: compareTimes,
            compareEmbeddedOffsetMs: comparison?.currentRows.embeddedOffsetMs ?? 0)
        // 换一条候选重建:没在放这首、或者关了跟随时从头看起,在跟随时直接落到当前句。
        .id(c.id)
    }

    /// 对照时按显示档取行。读音那份跟原文那份行数不一样时退回原文那份:对照的下标是按原文那份算的。
    private static func rowsForMode(_ mode: LyricsManagerDisplayMode, _ rows: PreviewRows) -> [LyricsPreviewRow] {
        mode == .romanization && rows.romanized.count == rows.plain.count ? rows.romanized : rows.plain
    }

    // 预览头部:这个候选实际匹配到的歌名 / 歌手 / 专辑,各占一行;哪一项是空的就不显示那一行,不留空白占位。
    // 每项最多两行、挂 `help` 看全文:截掉的总是尾巴,尾巴恰恰是版本信息(「(2023 Remaster)」「feat. …」),所以宁可
    // 换行;不用居中省略(一行中间挖个洞读着费劲);封顶两行,不然一条候选能撑出五六行。
    @ViewBuilder
    private func candidateMatchInfo(
        _ c: LyricsSearchService.Candidate, titleFont: Font, detailFont: Font = .caption2
    ) -> some View {
        if !c.title.isEmpty {
            Text(c.title)
                .font(titleFont)
                .lineLimit(2)
                .help(c.title)
        }
        if !c.artist.isEmpty {
            Text(c.artist)
                .font(detailFont)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .help(c.artist)
        }
        if !c.album.isEmpty {
            Text(c.album)
                .font(detailFont)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .help(c.album)
        }
    }

    // 封面缩略图——没有 URL(这个源本来就没给,比如 LRCLIB 恒无)或者加载失败/加载中,
    // 一律显示同一个占位图标,不特意区分"没有"和"加载中"这两种状态,用户不需要关心
    // 这个区别。候选封面地址是各源的原图(可到 3000px),必须走 CachedImage 的缩略档在解码期
    // 降采样,别换成 AsyncImage:那会整张解码,十几条候选就是几百 MB。
    @ViewBuilder
    private func coverThumbnail(_ url: URL?, size: CGFloat, cornerRadius: CGFloat) -> some View {
        CachedImage(url: url) { coverPlaceholder(cornerRadius: cornerRadius) }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private func coverPlaceholder(cornerRadius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(.quaternary)
            .overlay(Image(systemName: "music.note").foregroundStyle(.secondary))
    }

    // 逐字/译文/罗马音——分别对应"是否有逐字时间戳""是否带翻译""是否带罗马音标注",
    // 跟 LyricsManagerView 详情页三个编辑区(歌词/译文/罗马音)用同一组图标,方便用户
    // 把候选列表里的图标和保存后详情页里的字段对上号。预览头部那一排;列表行用只画图标的 `characteristicIcons`。
    private func characteristicBadges(
        _ c: LyricsSearchService.Candidate, source: String,
        isCurrent: Bool, duplicate: LyricsCandidateDuplicates.Match?
    ) -> some View {
        // WrapLayout 而不是 HStack:最多可能同时有六个标签(逐字/译文/罗马音/来源/内容或文字相同/当前使用),
        // 挤不下时该折行,不该被裁掉。
        WrapLayout(horizontalSpacing: 5, verticalSpacing: 4, rowAlignment: .leading) {
            // 橙色、放在最前:后面几个说这条候选有什么,这一个是用之前必须知道的限制。
            if c.isPlainTextOnly {
                characteristicBadge(L10n.t("无时间戳"), "exclamationmark.triangle.fill", .orange)
            }
            if c.hasWordTiming {
                characteristicBadge(L10n.t("逐字时间轴"), "text.word.spacing", LyricsFeatureTint.wordTiming)
            }
            if c.hasTranslation {
                characteristicBadge(L10n.t("译文"), "character.book.closed", LyricsFeatureTint.translation)
            }
            // 「自带」:标的是歌词源给了读音。预览和歌词窗口里的读音还包括按设置现算的,没这个标记的也可能有读音,
            // 悬停说清楚,不然看着像标记和预览对不上。
            if c.hasRomanization {
                characteristicBadge(L10n.t("自带读音"), "textformat.abc", LyricsFeatureTint.romanization, latinIcon: true)
                    .help(Self.sourceRomanizationNote)
            }
            // 来源:用它在别处(歌词管理列表、设置里的来源勾选)一贯的身份色,一眼能对上号。
            sourceBadge(source, link: LyricsSourceLink.url(source: source, stored: c.sourceURL))
            if let duplicate {
                // 跟排在前面的某个源一样(见 LyricsCandidateDuplicates):词和每行时间都一样写「内容相同」,只有词一样
                // 写「文字相同」;逐字时间与译文不比,所以不写「完全相同」,悬停说明把口径讲清。**只标注不隐藏**——
                // 用户可能就是要这个源的译文/逐字轨,参考做法整条丢弃的路子不学。灰色:它是"这条跟别人重复"的
                // 提示,不是加分项。
                let anchor = sourceDisplayName(duplicate.anchor)
                characteristicBadge(
                    String(format: duplicate.sameTimeline ? L10n.t("歌词内容与 %@ 相同") : L10n.t("歌词文字与 %@ 相同"),
                           anchor),
                    "equal.circle", .secondary)
                    .help(duplicate.sameTimeline
                          ? L10n.t("歌词文字和每行时间均相同（未比较逐字时间和译文）；该候选仍可能包含其他来源没有的逐字时间轴或译文")
                          : L10n.t("歌词文字相同，每行时间不同；该候选仍可能包含其他来源没有的逐字时间轴或译文"))
            }
            if isCurrent, let text = effectiveCurrentPick.badgeText {
                characteristicBadge(text, effectiveCurrentPick.badgeIcon, LyricsFeatureTint.manualPick)
                    .help(effectiveCurrentPick.badgeHelp)
            }
            if isCurrent {
                // 这首歌眼下真正在用的就是这一条。实心填充,跟上面几个描述性标签区分开 ——
                // 那几个说的是"这条候选有什么",这一个说的是"你现在用的是它"。
                Label(L10n.t("当前使用"), systemImage: "checkmark.seal.fill")
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor, in: Capsule())
            }
        }
        .font(.caption2)
    }

    /// 名字和颜色走全局那一份:Spotify、Amazon Music、KKBOX 的本地歌词不在 `LyricsSource` 里,别改成按枚举取名
    /// (取不到就露出小写的原始 id)。要链回的源(`LyricsSourceLink.pageHosts`)带了歌词页时,同歌词管理详情的来源胶囊:名字后加「↗」,
    /// 点了经 `LyricsSourceLinkOpener` 打开;按钮先接住点击,不会顺带选中这一行。
    @ViewBuilder
    private func sourceBadge(_ source: String, link: URL? = nil) -> some View {
        let tint = sourceColor(source)
        let badge = Text(sourceDisplayName(source) + (link == nil ? "" : " ↗"))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.12), in: Capsule())
        if let link {
            Button {
                LyricsSourceLinkOpener.open(link)
            } label: {
                badge
            }
            .buttonStyle(.plain)
            .onHover { inside in
                if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
            .help(LyricsSourceLinkOpener.help(source: source))
        } else {
            badge
        }
    }

    /// 「分数 742 · 82 行」那一行,带一个悬停说明,摊开分数是怎么加出来的。被排除的候选(分数 -1)不写分数,直接写原因
    /// (「不可用：不含时间戳」):-1 不是分很低,是这条被判定不能自动选用。
    @ViewBuilder
    private func scoreLine(_ c: LyricsSearchService.Candidate, font: Font) -> some View {
        let label = if c.isStored {
            Text(String(format: L10n.plural("已保存的版本 · %@ 行", count: c.lineCount), "\(c.lineCount)"))
        } else if c.isImported {
            Text(String(format: L10n.plural("从文件导入 · %@ 行", count: c.lineCount), "\(c.lineCount)"))
        } else if Self.isExcluded(c), let reason = c.scoreTerms.first, reason.isRejection {
            Text(String(format: L10n.t("不可用：%@"), reason.label)).foregroundStyle(.orange)
        } else {
            Text(String(format: L10n.plural("分数 %@ · %@ 行", count: c.lineCount), "\(c.score)", "\(c.lineCount)"))
        }
        Group {
            if c.isStored {
                QuickHelpLabel(text: L10n.t("这首歌曲当前使用的歌词，读取自本机缓存，未参与本轮评分。搜索结果中出现相同歌词时以该结果替代")) { label }
            } else if c.isImported {
                QuickHelpLabel(text: L10n.t("从本机文件导入，未参与评分；采用后不会被自动匹配替换")) { label }
            } else if c.scoreTerms.isEmpty {
                // 没有可摊开的明细就别摆一个点了什么都没有的问号。
                label
            } else {
                // 悬停(短延迟)或点问号都能弹出明细;别换成 .help():系统 tooltip 要悬停约两秒才出,点击也没反应。
                QuickHelpLabel(text: scoreExplanation(c)) { label }
            }
        }
        .font(font)
        .foregroundStyle(.secondary)
    }

    /// 分数那一行,后面接源自报的曲长(`durationLabel`)。一行放不下时曲长换到下一行,分数那段(连同问号)整段留在第一行:
    /// 并排时 SwiftUI 只把分数那段折成两行,问号按两行的高度居中,跟文字错开。
    private func metaLine(_ c: LyricsSearchService.Candidate, font: Font) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                scoreLine(c, font: font).fixedSize()
                durationLabel(c, font: font).fixedSize()
            }
            VStack(alignment: .leading, spacing: 2) {
                scoreLine(c, font: font)
                durationLabel(c, font: font, separated: false)
            }
        }
    }

    /// 「 · 4:31（+12 秒）」:这个源标注的曲长,跟这首差 2 秒以上时写差多少,差到算另一个版本(LyricsCandidateDuration)
    /// 时标橙。源没给时长时不出;借的是同一条录音别家报的(`durationBorrowedFrom`)时悬停说明写是哪家。
    @ViewBuilder
    private func durationLabel(_ c: LyricsSearchService.Candidate, font: Font, separated: Bool = true) -> some View {
        if c.sourceDurationSecs > 0 {
            Text((separated ? " · " : "") + durationText(c))
                .font(font)
                .foregroundStyle(LyricsCandidateDuration.isOff(candidate: c.sourceDurationSecs, song: durationSecs)
                                 ? Color.orange : Color.secondary)
                .lineLimit(1)
                .help(durationHelp(c))
        }
    }

    private func durationHelp(_ c: LyricsSearchService.Candidate) -> String {
        let reported = durationSecs > 0
            ? String(format: L10n.t("歌词源标注的曲目时长，这首歌曲时长 %@"), LyricsCandidateDuration.clock(durationSecs))
            : L10n.t("歌词源标注的曲目时长")
        guard !c.durationBorrowedFrom.isEmpty else { return reported }
        let borrowed = String(format: L10n.t("该歌词源未提供时长，此为同一录音在 %@ 标注的时长"),
                              sourceDisplayName(c.durationBorrowedFrom))
        return durationSecs > 0
            ? borrowed + "\n" + String(format: L10n.t("这首歌曲时长 %@"), LyricsCandidateDuration.clock(durationSecs))
            : borrowed
    }

    private func durationText(_ c: LyricsSearchService.Candidate) -> String {
        let clock = LyricsCandidateDuration.clock(c.sourceDurationSecs)
        guard let diff = LyricsCandidateDuration.differenceSecs(candidate: c.sourceDurationSecs, song: durationSecs),
              abs(diff) >= LyricsCandidateDuration.negligibleSecs else { return clock }
        let signed = String(format: L10n.t("%@ 秒"), (diff > 0 ? "+" : "\u{2212}") + "\(abs(diff))")
        return L10n.usesFullWidthBrackets ? "\(clock)（\(signed)）" : "\(clock) (\(signed))"
    }

    /// 分数说明文案本体在 ScoreTerm.explanation(跟「解析决策」弹窗共用),这里只是转发。
    private func scoreExplanation(_ c: LyricsSearchService.Candidate) -> String {
        LyricsSearchService.ScoreTerm.explanation(score: c.score, terms: c.scoreTerms)
    }

    /// latinIcon:图标必须画成拉丁字母才说得通(「罗马音」),理由见 LatinIconLabel。
    @ViewBuilder
    private func characteristicBadge(
        _ text: String, _ icon: String, _ tint: Color, latinIcon: Bool = false
    ) -> some View {
        Group {
            if latinIcon {
                LatinIconLabel(text, systemImage: icon)
            } else {
                Label(text, systemImage: icon)
            }
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(tint.opacity(0.12), in: Capsule())
    }

    /// 用户还没自己选过时,按此刻的「当前使用」挑默认选中;每来一批候选、宿主刷新了来源时各评估一次。
    private func autoSelect() {
        guard !userPickedSource else { return }
        if let current = candidates.first(where: isCurrentCandidate) {
            selectedSource = current.id
        } else if let stored = storedCandidate, shownCandidates.first?.id == stored.id {
            selectedSource = stored.id
        } else if let current = effectiveCurrentSource, candidates.contains(where: { $0.source == current }) {
            selectedSource = current
        } else if selectedSource == nil {
            selectedSource = shownCandidates.first?.id
        }
    }

    private func load() async {
        searchGeneration += 1
        let generation = searchGeneration
        // 没有歌名就不搜(没在播放时打开、或者用户把歌名清空了):空歌名交给引擎只会回一串英文报错。
        guard !LyricsManagerSearch.query(title).isEmpty else {
            // 上一轮还在跑就叫停(把歌名清空之后按回车):代号已经换了,它的结果没人要,别让它跑到兜底时限。
            LyricsSearchService.shared.cancelRunning(for: searchOwner)
            isSearching = false
            return
        }
        candidates = []
        candidatesRevision &+= 1
        listFocusPending = true
        searchedQuery = [title, artist, album]
        coverPrewarm?.cancel()
        coverPrewarm = nil
        storedCandidate = makeStoredCandidate()
        loadError = nil
        // 先选中存着的那一版:搜索结果陆续到达期间右边一直是现在用的歌词。
        selectedSource = shownCandidates.first?.id
        userPickedSource = false
        networkLooksDown = false
        instrumental = false
        tracksFoundNoLyrics = []
        sourcesDone = 0
        sourcesTotal = 0
        searchRound = 1
        sourceFailureReasonCodes = [:]
        sourceResumeAt = [:]
        showsSameGroup = false
        showsExcludedGroup = false
        // 这一轮开着的源,跟引擎子进程读同一份 features.json;语义见 enabledSources 的注释。
        enabledSources = Set(FeatureSettingsStore.shared.lyricsSources.map(\.rawValue) + activeLyricPluginSourceNames())
        isSearching = true
        do {
            // 交出去搜的三项去掉首尾空白(框里打的内容不动):多出来的空格会原样进各个源的查询。
            try await LyricsSearchService.shared.search(owner: searchOwner, artist: LyricsManagerSearch.query(artist),
                                                        title: LyricsManagerSearch.query(title),
                                                        album: LyricsManagerSearch.query(album),
                                                        durationSecs: durationSecs,
                                                        // 查询词改过就不带:搜的已经不是这一条(条目里存的检索歌名不该再套上去)。
                                                        key: isDirty ? nil : songKey) { update in
                guard generation == searchGeneration else { return } // 已经有更新的一轮在跑,这批结果作废
                defer { revealSelection() }
                candidates = update.candidates
                candidatesRevision &+= 1
                keepCurrentHit()
                // 列表是懒加载的:不预热,封面要等滚到那一行才开始下。上一批的预热先停,新一批按排序从头取图,
                // 前几张多半就是上一批正在下的,会并进同一个请求。
                coverPrewarm?.cancel()
                coverPrewarm = ImageMemoryCache.shared.prewarm(update.candidates.compactMap(\.coverURL))
                networkLooksDown = update.networkLooksDown
                instrumental = update.instrumental
                tracksFoundNoLyrics = update.tracksFoundNoLyrics
                sourcesDone = update.sourcesDone
                sourcesTotal = update.sourcesTotal
                searchRound = update.round
                sourceFailureReasonCodes = update.sourceFailureReasonCodes
                sourceResumeAt = update.sourceResumeAt
                // 默认项优先选"这首歌眼下实际生效的来源"(currentSource)——候选是陆续
                // 到达的,currentSource 对应的那条不一定在第一批就到,所以只要用户还没
                // 手动点过(userPickedSource),每来一批新候选都重新评估一次,等它一出现
                // 就切过去,不是只在第一次到达时判断一锤子买卖。用户已经手动点过之后这里
                // 整段直接跳过,不会倒回去抢用户已经选定的行。
                // currentSource 为空(比如这首歌还没有任何已生效来源)或它对应的候选
                // 始终没搜到时,退回"目前排最前"兜底,且只兜底一次(已经选中过东西就不再
                // 因为"还是没等到 currentSource"而重新改选)。
                // 存着的那一版先占着选中;搜到同一份(来源和正文都一样)时换到那一条上,同来源但正文不一样
                // (手改过)时仍停在存着的那一版。
                autoSelect()
            }
        } catch {
            if generation == searchGeneration { loadError = ErrorText.describe(error) }
        }
        guard generation == searchGeneration else { return } // 别让旧一轮的收尾把新一轮的"正在搜索"关掉
        isSearching = false
        // 搜完只剩「不可用」那一组时展开它,每一行写着不可用的原因;组头照样能收起。
        if sidebarLayout.onlyExcluded { showsExcludedGroup = true }
        takeListFocus()
    }
}

/// 正在放的那首对应的缓存 key(实际命中优先,没有条目退 normalizedKey,跟「搜索歌词…」窗口算写回 key 同一套),换歌才变。
/// 搜索面板拿它跟自己那首比,决定预览要不要标出此刻唱到哪一句。
@MainActor
private final class LyricsSearchNowPlaying: ObservableObject {
    @Published private(set) var key: String?
    /// 「歌名 · 歌手」,没在放时 nil。
    @Published private(set) var displayText: String?
    /// 屏上换成了播放器自家那份时是哪份,显示主歌词时 nil。
    @Published private(set) var playerLyrics: PlayerLyricsShown?
    /// 播放器标成不可用的指令。变了就重算预览里能不能点句子跳转(`acceptsSeek` 自己不发布)。
    @Published private(set) var blockedCommands: Set<PlayerCommand> = []
    private var commandsSub: AnyCancellable?
    private var sub: AnyCancellable?
    private var playerLyricsSub: AnyCancellable?
    private var displaySub: AnyCancellable?

    init() {
        let p = PlaybackCoordinator.shared
        sub = Publishers.CombineLatest3(p.$artist, p.$title, p.$album)
            .map { artist, title, album -> String? in
                guard !artist.isEmpty || !title.isEmpty else { return nil }
                return EnrichCacheReader.resolvedKey(artist: artist, title: title, album: album)
                    ?? EnrichCacheKeys.normalizedKey(artist: artist, title: title, album: album)
            }
            .removeDuplicates()
            .sink { [weak self] in self?.key = $0 }
        displaySub = Publishers.CombineLatest(p.$title, p.$displayArtist)
            .map { title, artist -> String? in
                guard !title.isEmpty else { return nil }
                return artist.isEmpty ? title : "\(title) · \(artist)"
            }
            .removeDuplicates()
            .sink { [weak self] in self?.displayText = $0 }
        commandsSub = p.$blockedCommands.removeDuplicates().sink { [weak self] in self?.blockedCommands = $0 }
        playerLyricsSub = LocalPlaybackSource.shared.$currentPlayerLyricsShown
            .removeDuplicates()
            .sink { [weak self] in self?.playerLyrics = $0 }
    }
}

/// 用一个零尺寸的 NSView 拿到所在的 NSWindow 交给 `SettingsWindowSurface`(同 LyricsManagerView 的 LyricsManagerWindowCapture)。
/// 搜索面板和「搜索歌词…」独立小窗用。
struct WindowSurfaceCapture: NSViewRepresentable {
    let surface: SettingsWindowSurface

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            if let window = view.window { surface.attach(window) }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        // 推到下一拍:attach 会改 @Published 的 isVisible,不能在视图更新当中改。
        if let window = nsView.window { DispatchQueue.main.async { surface.attach(window) } }
    }
}

/// 候选卡片上「跟当前使用差在哪」:卡片上不占一行,悬停整张卡片时在卡片右侧弹整句;选中那张不弹(预览里已有同一句小结)。
/// 不悬停时整句仍在无障碍标签里。卡片高度不随悬停变,别改回卡片里的一行字。自己观察 `CandidateRowDiffStore`:
/// 结果交回时只重算这层,卡片内容不跟着重算。key 为 nil 时没有对照(在用那条、没有当前使用)。
private struct CandidateRowDiffNote: ViewModifier {
    @ObservedObject var store: LyricsSearchSheet.CandidateRowDiffStore
    let key: String?
    let popsUp: Bool

    func body(content: Content) -> some View {
        let result = key.flatMap { store.results[$0] }
        let full: String? = if case .digest(let d)? = result { Self.text(d).full } else { nil }
        let pending = key != nil && result == nil
        content
            .hoverNote(popsUp ? full ?? (pending ? L10n.t("对照中…") : nil) : nil, arrowEdge: .trailing)
            .overlay(alignment: .bottomLeading) {
                if let full {
                    Color.clear
                        .frame(width: 1, height: 1)
                        .accessibilityElement()
                        .accessibilityLabel(full)
                }
            }
    }

    struct Texts {
        let short: String
        let full: String
        let icon: String
        let tint: Color
    }

    /// 有整体时间差时,扣掉它仍对不上的那几处接在整句后面说「另有 N 处」,别拼进列表里跟整体差并列。
    static func withResidual(_ text: String, _ d: LyricsCandidateComparison.RowDigest) -> String {
        guard d.overallShiftMs != nil, d.residualRetimed > 0 else { return text }
        return String(format: L10n.plural("%1$@，另有 %2$@ 处时间相差超过 0.5 秒", count: d.residualRetimed), text, "\(d.residualRetimed)")
    }

    /// 行上的短句和悬停的整句。计数口径同预览里的 `comparisonSummary`(改字、时间差按块,只一边有的按句);时间轴整体错开时
    /// 写「整体晚 0.42 秒」,不再把错开的每一块各算一处时间差。「文字一致 · …」用整句键,别拿「文字一致」跟别的片段拼:
    /// 它在别处是标签,有的语言首字母大写、跟后面的片段性数不搭。
    static func text(_ d: LyricsCandidateComparison.RowDigest) -> Texts {
        let s = d.summary
        var parts: [String] = []
        if s.changed > 0 { parts.append(String(format: L10n.plural("%@ 处文字不同", count: s.changed), "\(s.changed)")) }
        if s.onlyCandidate > 0 { parts.append(String(format: L10n.plural("多 %@ 句", count: s.onlyCandidate), "\(s.onlyCandidate)")) }
        if s.onlyCurrent > 0 { parts.append(String(format: L10n.plural("少 %@ 句", count: s.onlyCurrent), "\(s.onlyCurrent)")) }
        let textSame = parts.isEmpty
        if let shift = d.overallShiftMs {
            parts.append(String(format: shift < 0 ? L10n.t("整体早 %@ 秒") : L10n.t("整体晚 %@ 秒"),
                                LyricsCompareLayout.secondsText(shift)))
        }
        if d.overallShiftMs == nil, d.residualRetimed > 0 {
            parts.append(String(format: L10n.plural("%@ 处时间相差超过 0.5 秒", count: d.residualRetimed), "\(d.residualRetimed)"))
        }
        if d.mostlyDifferent {
            return Texts(short: L10n.t("歌词大部分不同"), full: withResidual(String(format: L10n.t("与当前使用相比：%@"), L10n.list(parts)), d),
                         icon: "xmark.circle", tint: .red)
        }
        if parts.isEmpty {
            let full = s.scriptVariants > 0 ? L10n.t("与当前使用的歌词文字一致，仅繁简写法不同")
                : s.resegmented > 0 ? L10n.t("与当前使用的歌词文字一致，仅分行不同")
                : L10n.t("与当前使用的歌词逐句一致")
            let short = s.scriptVariants > 0 ? L10n.t("文字一致 · 繁简写法不同")
                : s.resegmented > 0 ? L10n.t("文字一致 · 分行不同")
                : L10n.t("逐句一致")
            return Texts(short: short, full: full, icon: "checkmark.circle", tint: .green)
        }
        let full = withResidual(String(format: L10n.t("与当前使用相比：%@"), L10n.list(parts)), d)
        if textSame {
            return Texts(short: withResidual(String(format: L10n.t("文字一致 · %@"), parts.joined(separator: " · ")), d), full: full, icon: "clock", tint: .blue)
        }
        return Texts(short: withResidual(parts.joined(separator: " · "), d), full: full, icon: "arrow.left.arrow.right.circle", tint: .orange)
    }
}
