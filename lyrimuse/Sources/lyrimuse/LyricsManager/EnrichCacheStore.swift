import Foundation
import LyrimuseCore
import os

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "lyrics-manager")

// 歌词管理窗口的数据层。跟 EnrichCacheReader(单条只读查询)不同,这里要读整个缓存做列表。
//
// **只读**:改动(保存编辑、采纳候选、批量锁定、标纯音乐、删除、清空、从快照恢复)一律经
// EnrichEditChannel 交给引擎执行,这里不写 enrich-cache.json、也不写 lyrics/ 歌词文件。
// 引擎把整份缓存握在内存里、每次存盘整份写回,是这份缓存唯一的写入方;App 在它背后改文件的话,
// 下一次存盘就会把改动盖掉。改完引擎已经存好盘,这里 reload 一次拿回它的结果。
//
// 用 JSONSerialization 而不是 Codable 读整个文件:enrichEntry(lyrimuse-engine/enrich.go)有几十个字段,
// 用一个只声明"我关心的几个字段"的 Codable 结构体去解,字段一多一改就对不上;原始字典只取要用的键。
@MainActor
public final class EnrichCacheStore: ObservableObject {
    public static let shared = EnrichCacheStore()

    /// 引用类型:筛选、排序、按专辑分组那几份结果数组只存引用,不各自复制整条(一万条时一份就是 5.6 MB)。字段全是 let,
    /// 别加可变字段。见 11 章决策 95。
    public final class Summary: Identifiable, Sendable {
        public var id: String { key }
        public let key: String
        public let artist: String
        // 引擎解析出的"官方歌手名"(网易云/QQ/MusicBrainz 核实过),没有则为空。
        //
        // 列表要用它:同一位歌手在不同曲目上可能被播放器报成完全不同的写法(一张专辑里一半曲目报英文名、
        // 一半报中文名),artistDisplayNames 那套归并只折繁简和大小写,救不了跨文字的别名。
        //
        // 合唱曲目上它是空的(引擎只在单一歌手时才给值),所以消费方要回退到 artist。
        // 这条自己没有时,借同一张专辑、同一个原始写法下别的条目认出来的(CanonicalArtistBorrow)。
        public let canonicalArtist: String
        /// 键里没有歌手时(网易云云盘里没匹配到曲库的歌,播放器只报歌名和时长),引擎按「歌名 + 时长」认出来的歌手
        /// (`inferred_artist`,见 03 章决策 32);键里有歌手时为空。只给显示、排序归并、搜索用,查缓存、写回、偏移仍用 `artist`。
        public let inferredArtist: String
        // 解析这条时的曲目真实时长(秒),引擎存进缓存的。手动搜索要用它 ——
        // 打分里时长匹配那一档权重很重,传 0 的话弹窗里的排名跟当初真正做决定用的那组
        // 分数不是一回事(见 LyricsSearchSheet 的用法)。老条目没有这个字段,为 0。
        public let durationSecs: Double
        public let title: String
        /// 键里的专辑那一段。按「歌手 + 歌名 + 专辑」查缓存、写回用它。
        public let album: String
        /// 给人看的专辑(列表那一列、筛选、排序、搜索、详情、搜歌词预填):键里有就是它,没有时用 YouTube Music 给这首
        /// 登记的(用 Kaset 放过的歌,引擎存的 `youtube_music_album`),见 `LocalPlaybackSource.albumOrListed`。
        public let displayAlbum: String
        /// 用 Kaset 放的这一版是 MV 版本(引擎的 `youtube_music_mv`):没有专辑,列表和详情里写「MV」;筛选、排序、
        /// 搜索、搜歌词预填都不把「MV」当专辑名。
        public let isListedMV: Bool
        /// 这首的封面(缓存里的 `cover_url`:播放器送来的存成本机文件,其余是各家图床的地址);没有为 nil。
        public let coverURL: URL?
        public let lyricsSource: String
        /// 这份歌词在源网站上的页面(`lyrics_source_url`,只有 `LyricsSourceLink.pageHosts` 里的源给),详情页来源胶囊的链接用。
        public let lyricsSourceURL: String
        /// 这份歌词要跟着显示的出处(`lyrics_credit`,只有纯文本时是 `plain_lyrics_credit`),详情页的署名用,见 `LyricsCredit`。
        public let lyricsCredit: LyricsCredit?
        public let hasWordTiming: Bool
        public let isManual: Bool
        /// 这份手改是从同一首歌的另一条写法同步来的副本时,原件的键(`lyrics_entity_origin`);不是副本时为空。
        public let manualOrigin: String
        /// 用户自己改过或采纳过的(同步来的副本不算):「手动调整」筛选、计数只数这些(18 章决策 30)。
        public var isManualOriginal: Bool { isManual && manualOrigin.isEmpty }
        /// 用户在「联网搜索候选歌词」里选定的源(引擎侧 `lyrics_source_choice`)。
        /// 空 = 没选过,由算法自由选。跟 `isManual` 是两件独立的事,详情页各显示各的徽章。
        public let sourceChoice: String
        /// 手动采纳留下的正文指纹(`manual_pick_sha`),空 = 没有。跟正文比对才知道还是不是那一份(ManualPickLock.mark)。
        public let manualPickSHA: String
        /// 用户点过「歌词正确」,认可的正是现在这一份(`LyricsConfirmation.entryKey` 非空;正文换了引擎就不写它)。
        public let isConfirmed: Bool
        // 译文是机翻补的(见引擎的 translate.go)还是歌词源自带的社区翻译。
        // 空 = 社区翻译(老条目没有这个字段,读成空正是事实)。
        public let lyricsTrSource: String
        public let hasTranslation: Bool
        // 有没有罗马音标注(lyrics_roma)。值一直存在缓存里,只是列表一直没显示 ——
        // 详情页有这一栏、"搜索候选歌词"弹窗也有对应徽章,唯独列表看不出来。
        public let hasRomanization: Bool
        public let hasLyrics: Bool
        /// 引擎联网确证过"这首本来就没有词"(lrclib 的 instrumental 或网易云的
        /// pureMusic,见引擎侧 enrichEntry.Instrumental)。
        ///
        /// 接到这个界面上来:值早就存在缓存里(这个类型一直在解码它,见下面
        /// `instrumental` 那个字段),但列表和详情页都只看 hasLyrics —— 于是一整批
        /// 确证过的纯音乐(LoL 原声带那些)显示成刺眼的红色「无歌词」,跟"没搜到"混为一谈。
        /// 悬浮窗/灵动岛/歌词窗口三处一直分得清,唯独这里没有。
        public let isInstrumental: Bool
        /// 有没有 plain_lyrics(没有时间戳的纯文本兜底,见引擎侧 enrichEntry.PlainLyrics 头注)。列表和详情页
        /// 据此区分"至少有纯文字可读"和"什么都没有",别把前者显示成红色「无歌词」。
        public let hasPlainTextFallback: Bool
        /// 引擎给现在这份歌词打的分(`lyrics_score`),没有为 0。「低可信」胶囊按它认(`LyricsManagerStatus.isLowConfidence`)。
        public let lyricsScore: Int
        /// 没有歌词时最近一轮没找到的原因,判不出为 nil(界面按普通的「无歌词」显示)。判据在 `EnrichSourcePresence.missReason`,跟遥测同一份。
        /// 有歌词、纯音乐、只有纯文本的条目不看它。
        public let missReason: TelemetryLyricsMiss?
        /// 这份歌词**当初是在几个源应答的情况下**定下来的。
        /// 0 = 老条目没有 `lyrics_sources_responded` 这个字段(不是"零个源应答")——
        /// 两者在界面上必须区分,所以消费方一律判 `> 0` 再显示。
        ///
        /// 摆到列表里(而不是只留在「解析决策」弹窗):缓存永久保留 + 20 秒总截止,首次解析本来就有运气成分
        /// (09 章决策 6);而 `needsLyricsRetry` 有一道「已有逐字就不重试」的闸(enrich.go),带逐字的
        /// "薄证据条目"(当初只有 ≤3 个源应答)升级重试永不触发,只能靠用户在列表里挑出来重搜。
        ///
        /// 刻意**不改**重试策略本身:那道闸有它的理由(逐字是质量的直接证据),而改判据
        /// 要 bump 打分版本、让全库走一遍 rescore —— 09 章决策 49 已经论证过这类代价。
        /// 这里只做"可见 + 可筛"。
        public let sourcesRespondedCount: Int

        /// true = 这一行不是缓存里真实存在的条目,是"这首歌正在联网搜歌词、引擎
        /// 还没写出任何结论"这段窗口期的占位行(见 `LyricsManagerView.refreshPlaceholder`)。
        /// 这个列表**只**读引擎写的缓存文件,搜索还没出结论那段
        /// 时间文件里压根没有这个 key,不是"有但没显示"。这一行不对应 `raw` 里任何 key,
        /// 编辑/删除/重新自动匹配这些操作对它都没有意义,消费方必须先判断这个字段。
        public let isSearching: Bool
        // 这条有没有引擎固化的解析决策记录(候选表+得分明细,见 lyrimuse-engine/decision.go)。
        // 只作按钮显隐用 —— 完整结构**懒解码**(decodedDecision(for)):结果只有打开「解析决策」弹窗那一刻
        // 才被消费,别在 rebuild 时对每条都做一轮 JSONSerialization.data + JSONDecoder 双重编解码。
        let hasDecision: Bool
        /// 这条的歌词内容上次真的变过是什么时候 —— 取自**导出的歌词文件的 mtime**
        /// (`lyrics/` 下这一条的逐行、译文、音译和各种逐字格式文件里最新的那个),
        /// nil = 磁盘上一个歌词文件都没有(压根没歌词的条目,export 会跳过它们)。
        ///
        /// 用文件 mtime 而不是缓存里的时间戳字段:缓存里**没有**一个真正表达"更新时间"的字段 ——
        /// `lyrics_decision.decided_at` 是"上次自动决策"(手改歌词不会动它),`translation_ts` /
        /// `peripheral_ts` / `lyrics_rescore_ts` 都是偏科的局部时间戳,覆盖率都不全。而 `lyrics/` 是六字段的
        /// 权威源,**所有**写入路径都经过它(都是引擎的导出,App 的改动也经它),只有没歌词的条目缺。
        ///
        /// 关键前提:`exportLyricsFiles` 写盘前会比对全文、逐字节相同就 `continue`
        /// (lyricsexport.go),所以 mtime 不会被"每次引擎启动都重写一遍"冲掉;只换逐字格式时,新写的
        /// 格式文件沿用旧格式文件的 mtime(lyricsexport.go 的 `inheritWordTime`,11 章决策 144)。
        /// 哪天那个跳过逻辑被去掉,这个字段就会集体失真(全变成最后一次启动时间),
        /// 而且**表现是静默的** —— 排序看着还在工作,只是结果全错。
        let lyricsUpdatedAt: Date?
        /// 这条记录最近一次搜歌词的时刻:首次解析和之后每一轮补搜 / 升级重试 / 重评里最晚的一个,都没有为 nil。
        /// 判据本体在 LyrimuseCore.EnrichLookupTime(selftest 覆盖)。
        ///
        /// 用途:详情页没有歌词文件时的「上次解析于」,`LyricsSortOrder` 里没有歌词文件 / 没有来源的尾块按它断平局。
        /// 不是 `lyricsUpdatedAt` 的替代品:mtime 是歌词正文上次真的变过,这个是上次搜过,搜了没换词也会往前走。
        let resolvedAt: Date?
        // ---- 预计算归一化键 ----
        // rebuild 时每条算一次存着,排序比较器、筛选谓词、专辑归并字典这些热路径只做字符串比较。别改回
        // 逐次现算 toSimplified(ICU CFStringTransform)+ lowercased:上千条数据一次交互就是上万次 ICU 调用。
        /// toSimplified(primaryArtist(展示歌手名)).lowercased() —— 歌手筛选/排序用。
        let normPrimaryArtist: String
        /// toSimplified(album).lowercased() —— 专辑筛选/排序/归并字典的键。
        let normAlbum: String
        /// 搜索谓词用的四个小写副本(搜索框每敲一键全量过滤一遍,别逐行现 lowercased)。
        let searchArtistLower: String
        let searchDisplayArtistLower: String
        let searchTitleLower: String
        let searchAlbumLower: String
        /// 各播放器原样报的写法(跟写法键不一样时才有),歌词管理显示「原始写法」用。
        let reportedNames: [SongVersions.ReportedName]
        /// `EnrichCacheKeys.looseKey(key)`,建好存着:每次读盘都要按它重排宽松索引,三万条现算要三百多 ms(繁简转换)。
        let looseKey: String
        /// 条目上的实体 id(`song`),没有为空。同曲写法计数(`songVersionCounts`)按它数。
        let songID: String
        /// 引擎记的语种(`song_language`)里预览要分开处理的粤语、台语,其余为 `.other`。
        let songLanguage: PreviewSongLanguage

        init(
            key: String,
            artist: String,
            canonicalArtist: String,
            inferredArtist: String,
            durationSecs: Double,
            title: String,
            album: String,
            displayAlbum: String,
            isListedMV: Bool,
            coverURL: URL?,
            lyricsSource: String,
            lyricsSourceURL: String = "",
            lyricsCredit: LyricsCredit? = nil,
            hasWordTiming: Bool,
            isManual: Bool,
            manualOrigin: String = "",
            sourceChoice: String,
            manualPickSHA: String = "",
            isConfirmed: Bool = false,
            lyricsTrSource: String,
            hasTranslation: Bool,
            hasRomanization: Bool,
            hasLyrics: Bool,
            isInstrumental: Bool,
            hasPlainTextFallback: Bool,
            missReason: TelemetryLyricsMiss?,
            sourcesRespondedCount: Int,
            isSearching: Bool,
            hasDecision: Bool,
            lyricsUpdatedAt: Date?,
            resolvedAt: Date?,
            normPrimaryArtist: String,
            normAlbum: String,
            searchArtistLower: String,
            searchDisplayArtistLower: String,
            searchTitleLower: String,
            searchAlbumLower: String,
            reportedNames: [SongVersions.ReportedName] = [],
            songID: String = "",
            lyricsScore: Int = 0,
            songLanguage: PreviewSongLanguage = .other
        ) {
            self.key = key
            self.artist = artist
            self.canonicalArtist = canonicalArtist
            self.inferredArtist = inferredArtist
            self.durationSecs = durationSecs
            self.title = title
            self.album = album
            self.displayAlbum = displayAlbum
            self.isListedMV = isListedMV
            self.coverURL = coverURL
            self.lyricsSource = lyricsSource
            self.lyricsSourceURL = lyricsSourceURL
            self.lyricsCredit = lyricsCredit
            self.hasWordTiming = hasWordTiming
            self.isManual = isManual
            self.manualOrigin = manualOrigin
            self.sourceChoice = sourceChoice
            self.manualPickSHA = manualPickSHA
            self.isConfirmed = isConfirmed
            self.lyricsTrSource = lyricsTrSource
            self.hasTranslation = hasTranslation
            self.hasRomanization = hasRomanization
            self.hasLyrics = hasLyrics
            self.isInstrumental = isInstrumental
            self.hasPlainTextFallback = hasPlainTextFallback
            self.missReason = missReason
            self.sourcesRespondedCount = sourcesRespondedCount
            self.isSearching = isSearching
            self.hasDecision = hasDecision
            self.lyricsUpdatedAt = lyricsUpdatedAt
            self.resolvedAt = resolvedAt
            self.normPrimaryArtist = normPrimaryArtist
            self.normAlbum = normAlbum
            self.searchArtistLower = searchArtistLower
            self.searchDisplayArtistLower = searchDisplayArtistLower
            self.searchTitleLower = searchTitleLower
            self.searchAlbumLower = searchAlbumLower
            self.reportedNames = reportedNames
            self.looseKey = EnrichCacheKeys.looseKey(key)
            self.songID = songID
            self.lyricsScore = lyricsScore
            self.songLanguage = songLanguage
        }

        /// 只给排序/筛选归并用(normPrimaryArtist、EnrichCacheStore.artistMap→distinctArtists→筛选下拉),
        /// **不用**于列表逐行渲染的文字:同一个人如果原始标签一时中文一时英文,会各自落进独立的缓存条目
        /// (key 用原始写法拼),逐行展示统一名会让两条本该能分清楚的记录在列表里长得一模一样。
        /// 筛选依然按这个统一名归并(选一位歌手,两条都要出来),"这一列具体显示哪个字符串"如实展示
        /// 每条记录自己的原始写法。
        var displayArtist: String { canonicalArtist.isEmpty ? shownArtist : canonicalArtist }

        /// 两条摘要每个存储属性都一样(按反射逐个比,加字段不用改这里)。增量补读拿它判这一行有没有真的变:引擎多数写盘只改
        /// 记账字段,列表行不变就沿用原来的对象,整表一行都没变就不发布新数组,主线程不用为三万行重新比对。
        static func sameContent(_ a: Summary, _ b: Summary) -> Bool {
            let x = Mirror(reflecting: a).children, y = Mirror(reflecting: b).children
            return x.count == y.count && zip(x, y).allSatisfy {
                $0.label == $1.label && String(describing: $0.value) == String(describing: $1.value)
            }
        }
        /// 列表、详情里歌手那一位:键里的歌手,没有时用引擎认出来的;都没有为空,界面写「未知歌手」。
        var shownArtist: String { artist.isEmpty ? inferredArtist : artist }
    }

    @Published public private(set) var summaries: [Summary] = []
    /// reload() 正在飞——给视图层判断"这是首次打开、summaries 还没有任何内容"用,好
    /// 展示一个"正在加载"占位而不是一片空白的 List。缓存文件有几千条、几十 MB,JSONSerialization 解析
    /// 要几百毫秒(见 reload() 内部注释),解析本身在后台线程跑、不卡主线程,但"完全没内容可看"的这段等待
    /// 时间仍然存在,需要占位提示。
    @Published public private(set) var isLoading = false
    /// summaries 每重建一次 +1 —— 给视图侧的 filtered 缓存当失效键(见 LyricsManagerView),
    /// 数组本身没做 Equatable,靠这个代数判断"列表内容换过了没有"。
    private(set) var summariesGeneration = 0
    /// 设置页「歌词库」卡要的几个数(各成色桶、译文 / 读音、待补搜),每次读盘在后台跟摘要一起算好。快照放掉也留着
    /// (几十个字节),也存盘(`digestURL`),启动时读回:进那一页先摆这份,不用为几个数字重新解析整份歌词库;
    /// 缓存没变就连读盘都省掉(`refreshLibraryDigest`)。读盘失败清掉,跟列表一起回到「没有数」。
    struct LibraryDigest: Equatable, Codable {
        var counts: LyricsLibraryStats.Counts
        var retryable: Int
        var fingerprint: FileFingerprint?
    }
    @Published private(set) var libraryDigest: LibraryDigest?
    /// 专辑归并展示名:归并键(toSimplified+小写)→ 首见原写法。随 summaries 重建一次
    /// (若做成计算属性、每次访问全量重建,List 每物化一行就要付一次 O(N) 次 ICU 变换,
    /// 是本模块里最重的操作之一)。
    @Published private(set) var albumDisplayMap: [String: String] = [:]
    /// 筛选下拉的候选集和各项的首数(全库口径),同样随 summaries 重建一次,不在 body 里现算。
    @Published private(set) var distinctArtists: [LyricsManagerFacet] = []
    /// 见 SummariesBundle.extraSources。来源筛选下拉靠它列出这几个,不然这些行按来源筛不出来。
    @Published private(set) var extraSources: [String] = []
    @Published private(set) var distinctAlbums: [LyricsManagerFacet] = []
    /// 歌词来源(`lyrics_source` 原值,没有来源的是空串)到首数。
    private(set) var sourceCounts: [String: Int] = [:]
    /// 宽松 key(`EnrichCacheKeys.looseKey`)到列表里第一条对得上的 key,随 summaries 在后台重建一次。
    /// 占位行每 5 秒核对一次、「回到当前播放」精确对不上时都要按宽松 key 找;逐条现算要对全库八千多个 key
    /// 各做一次繁简转换,放在主线程上。
    private var looseKeyIndex: [String: String] = [:]
    /// key 到它在 summaries 里的下标,随 summaries 一起重建(见 summary(forKey:))。
    private var summaryIndex: [String: Int] = [:]
    /// 实体 id(条目上的 `song`)到这首歌有几种写法,随 summaries 一起重建(见 songVersionCount(forKey:))。
    private var songVersionCounts: [String: Int] = [:]
    /// 读盘失败(缓存读不出、正文补不回):下一次读成功就清。
    @Published private var loadError: String?
    /// 写入失败(保存、删除、清空没做成):只在下一次写成功、或调用方 `dismissEditError()` 时清 ——
    /// 不能跟读盘失败共用一个字段,否则每 5 秒一次的轮询重读一成功就把刚报的写入失败抹掉,红字一闪即逝,
    /// 删除后的「已删除」反馈据此判断成功与否也就跟着不可靠。
    @Published private var editError: String?
    /// 界面上那条红字:写入失败优先(那是用户刚做的事没做成)。
    public var lastError: String? { editError ?? loadError }

    /// 整份记录文件读不出来(内容坏了、没有读的权限)。跟「真的没有记录」分开:那时列表也是空的,但歌词文件多半还在。
    struct UnreadableLibrary: Equatable {
        /// `.damaged`(内容坏了)或 `.unreadable`(读不了,多半是没有权限)。
        var outcome: LyricsLibraryReadOutcome
        /// 歌词文件夹里还有歌词文件。
        var keepsLyricsFiles: Bool
        /// 有自动备份可以恢复。
        var hasBackups: Bool
        var offersRestore: Bool { outcome.isRestorable && hasBackups }
    }
    /// 上一次整份读盘失败时的情形,读成功就清(11 章决策 218)。
    @Published private(set) var unreadable: UnreadableLibrary?
    /// 「⋯」里能不能从自动备份恢复:读得出来时随时可以,读不了时恢复不了(`LyricsLibraryReadOutcome.isRestorable`)。
    var allowsRestore: Bool { unreadable?.outcome.isRestorable ?? true }
    /// 列表中间已经在说读不出来时,底下的红字只留写入失败。
    var footerError: String? { unreadable == nil ? lastError : editError }
    /// 解不开的那一版记录文件:没换过就不用每次轮询都整份再解一遍。
    private var damagedFingerprint: FileFingerprint?

    /// 换了一首歌之类:上一首的写入失败不该挂在这一首的详情页上。
    public func dismissEditError() { editError = nil }
    // 缓存 JSON 文件本身 + lyrics/ 权威源文件夹里所有文件的总大小——"歌词管理"侧栏「⋯」菜单
    // 展示用,让用户知道这个"解析一次永久保留"的缓存实际占了多少磁盘空间。跟 reload()
    // 同一次磁盘扫描顺带算出来,不为这一个数字单独再打开一轮文件 I/O。
    @Published public private(set) var totalSizeBytes: Int64 = 0

    /// 「占用空间」的**唯一**渲染口径。
    ///
    /// 同一个字节数现在有三处要显示(「歌词管理」侧栏「⋯」的段头、自动备份菜单里每份快照、设置页
    /// 「歌词库」那一行),各自 `ByteCountFormatter()` 的话迟早在单位或小数位上分叉 ——
    /// 同一个数在两扇窗口里写法不同,用户只会以为自己看错了。放在**发布这个数字的类型上**
    /// 而不是某个 View 里:数字和它的写法待在一起,下一处要用的人一眼就找得到。
    ///
    /// `.file` 而不是限定 `.useMB`:总量从几百 KB(刚起步)到几十 MB(用了很久)跨度很大,
    /// 让系统按量级自己挑单位,也顺带跟着用户的地区习惯走。
    static func byteText(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    /// 最近一次破坏性操作(清空/批量删除)之前打的那份自动快照落在哪。nil = 这次没打成
    /// (库本来就是空的,或者写盘失败)。UI 据此如实告诉"能不能撤回",绝不能默认
    /// 有备份 —— 那比没有备份更危险。
    @Published private(set) var lastAutoSnapshotURL: URL?

    static let cacheURL = LyrimusePaths.configFile("lyrimuse-enrich-cache.json")
    // 读 FeatureSettingsStore 的计算属性,而不是编译期定死的 static let——用户可在
    // "歌词"设置分类里自定义文件夹位置,这里必须跟引擎那边(main.go 读
    // features.LyricsDir)认的是同一个位置,否则列歌词文件的修改时间、找导出的文件、
    // 判断废纸篓在不在同一个卷上时看的都是别的目录。
    private static var lyricsDir: URL { FeatureSettingsStore.shared.effectiveLyricsDir }

    /// 歌词目录跟主目录(废纸篓所在)不在同一个卷上:引擎把歌词文件挪进废纸篓会失败、改成直接删
    /// (lyrimuse-engine/enrichedit.go `trashFile`)。读不出卷信息时按同一个卷算。
    /// 要问文件系统,歌词目录在没响应的网络盘上时会卡住,别在主线程上调。
    nonisolated private static func missesTrash(lyricsDir: URL) -> Bool {
        let keys: Set<URLResourceKey> = [.volumeIdentifierKey]
        guard let dirVolume = try? lyricsDir.resourceValues(forKeys: keys).volumeIdentifier,
              let homeVolume = try? FileManager.default.homeDirectoryForCurrentUser.resourceValues(forKeys: keys).volumeIdentifier
        else { return false }
        return !dirVolume.isEqual(homeVolume)
    }

    /// 最近一次在后台查到的:哪个歌词目录、挪不挪得进废纸篓。界面文案读它,画界面时不查卷。
    @Published private var trashVolume: (lyricsDir: URL, misses: Bool)?

    /// 在后台查一次此刻的歌词目录。开窗、换歌词文件夹时调。
    func refreshTrashVolume() {
        let dir = Self.lyricsDir
        Task {
            let misses = await Task.detached(priority: .userInitiated) { Self.missesTrash(lyricsDir: dir) }.value
            // 查的这会儿又换了文件夹:那次自己会查。
            guard dir == Self.lyricsDir else { return }
            trashVolume = (dir, misses)
        }
    }

    /// 删这么多条之前会不会先自动备份,给确认框和多选面板写文案用。还没查到(刚开窗、刚换文件夹、网络盘没响应)时说会备份,
    /// 调用方把这句话交给 `delete(keys:snapshot:)`,那里照着备份。
    func deletionTakesSnapshot(count: Int) -> Bool {
        if count >= Self.autoSnapshotDeleteThreshold { return true }
        guard let trashVolume, trashVolume.lyricsDir == Self.lyricsDir else { return true }
        return trashVolume.misses
    }

    private var raw = EnrichRawSnapshot()
    // true = 内存里没有可用的快照:从没读过、上次读盘失败,或被 `dropSnapshotIfIdle` 清掉了。改动交给引擎
    // 之后据此决定要不要 reload(没人在看就不读)。
    private var isReleased = true {
        didSet { if summariesLoaded == isReleased { summariesLoaded = !isReleased } }
    }
    /// 列表是不是一份读好的快照(`isReleased` 的反面)。首次开窗、快照放掉后再开的那几秒是 false:界面的首数留空,
    /// 不写 0,看着像歌词库被清空了。见 11 章决策 186。
    @Published public private(set) var summariesLoaded = false
    // 正在看这份快照的界面(「歌词管理」窗口)。都不看了 `releaseDelay` 之后清掉快照:
    // 开着「歌词管理」时它连同列表约占 300 MB。
    private var snapshotHolders: Set<String> = []
    private var releaseTask: Task<Void, Never>?
    private static let releaseDelay: Duration = .seconds(5)
    // 交给引擎、还没回结果的改动数(见 commit)。不为 0 时不清快照:改完要 reload 刷新列表。
    private var editsInFlight = 0

    private init() {
        libraryDigest = Self.loadDigest()
    }

    private static let digestURL = LyrimusePaths.cacheFile("lyrimuse-library-digest.json")

    private static func loadDigest() -> LibraryDigest? {
        FileIO.decodeJSON(LibraryDigest.self, from: digestURL)
    }

    private func setLibraryDigest(_ digest: LibraryDigest?) {
        guard libraryDigest != digest else { return }
        libraryDigest = digest
        let url = Self.digestURL
        // 排在同一条串行队列上按调用顺序写:各起一个后台任务的话,先发起的可能后写完,盘上留下的是旧的那份。
        Self.digestWriteQueue.async {
            if let digest, let data = try? JSONEncoder().encode(digest) {
                FileIO.write(data, to: url)
            } else {
                FileIO.remove(url)
            }
        }
    }

    private static let digestWriteQueue = DispatchQueue(label: "lyrimuse.library-digest-write", qos: .utility)

    // 缓存文件设计上永久不清理("解析一次永久保留"),攒到几百条、几 MB 后
    // JSONSerialization 解析整份文件要 30ms 以上——若直接在 MainActor 上同步做,开窗/点
    // "刷新"都会卡一下,且随缓存变大越来越慢。这里把读文件+解析挪到后台线程,只在算完
    // 之后回 MainActor 赋值。box 用 @unchecked Sendable 包一层,是因为 JSONSerialization
    // 解出来的 [String: [String: Any]] 含 Any,编译器没法证明它是 Sendable,但这里的跨
    // 线程访问本来就有明确的先后顺序(detached task 算完、await 完了才读 box),不是真的
    // 并发写。
    /// 上一次成功读盘时缓存文件的 (mtime, size) 指纹 —— onlyIfChanged 的门控依据。
    private var lastLoadedFingerprint: FileFingerprint?
    /// 门控里看过的那一版单条快照 / 待落盘条目(`overlayChanged`),同一版只看一次。
    private var lastSeenSnapshotFingerprint: FileFingerprint?
    private var lastSeenPendingFingerprint: FileFingerprint?
    /// 这份快照读进来时叠上去的待落盘条目、单条快照各是哪一版(见 reloadIfStale)。
    private var loadedOverlayFingerprints: (pending: FileFingerprint?, playing: FileFingerprint?) = (nil, nil)

    struct FileFingerprint: Equatable, Codable {
        var mtime: Date
        var size: Int64
    }

    /// 被动补读(`reload(onlyIfChanged: true)`,轮询、窗口重新露出来)和改动之后的重读(`reloadAfterEdit`)接着用的底子:
    /// 列表这一版读的那份索引每条的校验值、上面叠了哪几条待落盘 / 正在播放的条目、借名那一份跨条目的状态。有它时只解码
    /// 变了的那几条、只重建这几行,别的行原样留着(`reloadIncrementally`);没有(从没读过、读的是主缓存、快照放掉了、
    /// 读盘失败)就整份读。侧栏「刷新」照旧整份读。见 11 章决策 164、165。
    private struct ReloadBase: Sendable {
        var fingerprints: EnrichIndexDiff.Fingerprints
        var overlaidKeys: Set<String>
        var borrow: BorrowState
    }
    private var reloadBase: ReloadBase?

    /// 借名(`CanonicalArtistBorrow`)跨条目的那一份:每条的槽位、有自己 canonical 的那几条、借名表。
    struct BorrowState: Sendable {
        /// key → 槽位;写法或专辑为空的没有。
        var slots: [String: String] = [:]
        /// 有自己 canonical 的那几条。
        var inputs: [String: CanonicalArtistBorrow.Input] = [:]
        var table: [String: String] = [:]
    }

    private nonisolated static func fileFingerprint(_ url: URL) -> FileFingerprint? {
        guard let info = FileIO.fileStat(url) else { return nil }
        return FileFingerprint(mtime: info.modified, size: Int64(info.size))
    }

    /// 在飞的那次 reload。设置页「歌词库」卡和歌词管理各自轮询、App 激活时也各调一次,扫库跑着的时候
    /// 它们可能在同一拍上各调一次 reload —— 同一份大文件解析两遍,还互相抢内存带宽,并发的第二次实测要慢好几倍。
    private var inFlightReload: Task<Void, Never>?

    /// 合并判据必须看「**正在跑**」,不能看「上次跑完的时间戳」。按 `lastReloadFinishedAt` 那种写法
    /// 挡不住同时起跑的两次 —— 两边进判据时它都还是旧值、双双放行,合并窗一次都不生效。
    ///
    /// 两种调用者语义不同,不能一视同仁地搭车:
    ///   - `onlyIfChanged == true`(轮询/App 激活这类**被动**触发):搭在飞的那次的车,
    ///     拿到的快照够用。
    ///   - `onlyIfChanged == false`(用户点「刷新」、clearAll 重试这类**显式**触发):要的是
    ///     "现在这一刻的盘上内容",搭车可能拿到它发起**之前**的快照,所以先等在飞的跑完
    ///     (串行化,不并发抢带宽)再自己完整跑一遍。
    ///
    /// - Parameter onlyIfChanged: true = 缓存文件的 (mtime, size) 指纹没变就什么都不做(App 每次激活都触发
    ///   一次 reload,而绝大多数激活时文件根本没变,整份重读+解析+重建+summaries 重发布 → List 全量 diff 全是
    ///   白跑;EnrichCacheReader 有同款 mtime 门控)。侧栏「刷新」保持默认 false:整份读,是兜底。
    public func reload(onlyIfChanged: Bool = false) async {
        await reload(onlyIfChanged: onlyIfChanged, tryIncremental: onlyIfChanged)
    }

    /// 改动交给引擎之后(保存、删除、采纳候选、从快照恢复,`reloadIfStale`):同显式刷新,等在飞的那次读完再自己读一遍,
    /// 拿的是改完之后盘上的内容;但先试增量(只解码变了的那几条),做不了再整份读。见 11 章决策 165。
    func reloadAfterEdit() async {
        let start = CFAbsoluteTimeGetCurrent()
        await reload(onlyIfChanged: false, tryIncremental: true)
        LyricsManagerBaseline.logAfterEditReload(since: start)
    }

    private func reload(onlyIfChanged: Bool, tryIncremental: Bool) async {
        if onlyIfChanged, let inFlight = inFlightReload {
            await inFlight.value
            return
        }
        // 用 while 而不是 if:两个显式调用方同时在等同一次在飞的读盘时,先醒的那个已经起了新的一次,
        // 后醒的要接着等它,不能也起一次并发去解析同一份文件。
        //
        // 等完必须顺手把**已经跑完**的那个引用清掉:醒来时起跑方可能还没轮到执行下面那行条件置空,
        // inFlightReload 仍指着这个已完成的 Task,而 await 一个已完成的 Task 立即返回、不让出主线程 ——
        // 不清就在主线程上原地空转,起跑方永远轮不到,整个 App 卡死。
        while let inFlight = inFlightReload {
            await inFlight.value
            if inFlightReload == inFlight { inFlightReload = nil }
        }
        let task = Task { await self.performReload(onlyIfChanged: onlyIfChanged, tryIncremental: tryIncremental) }
        inFlightReload = task
        await task.value
        // 必须**条件**置空。无条件 `inFlightReload = nil` 会抹掉别人在飞的 Task,
        // 下一个调用者又并发跑一遍,等于把这个 bug 原样放回来。selftest 钉着这一行。
        if inFlightReload == task { inFlightReload = nil }
    }

    private func performReload(onlyIfChanged: Bool, tryIncremental: Bool) async {
        let cacheURL = Self.cacheURL
        if onlyIfChanged,
           let fp = Self.fileFingerprint(cacheURL),
           fp == lastLoadedFingerprint,
           !(await overlayChanged(cacheFingerprint: fp)) {
            return
        }
        if onlyIfChanged, unreadable != nil, let damagedFingerprint, damagedFingerprint == Self.fileFingerprint(cacheURL) { return }
        // "缓存占用"这个数字只是侧栏「⋯」里一个菜单段头,不是 List 要渲染的内容,别跟 JSON 解析捆在同一个
        // detached task 里让 summaries 多等一轮 lyrics/ 目录扫描:用 refreshSizeBytes()(delete 完刷新占用数字
        // 用的同一条路径)独立算、独立更新。
        refreshSizeBytes()
        let reloadStart = CFAbsoluteTimeGetCurrent()
        if tryIncremental, !isReleased, let base = reloadBase,
           await reloadIncrementally(base: base, start: reloadStart) {
            return
        }
        // @Published 同值赋值也会发变更通知,观察这个 store 的整个窗口跟着重算一遍 body:只在真的变了时赋值。
        // 读不出来的时候列表中间摆着按钮,轮询补读不换成「正在加载」;点「重新读取」才换。
        if summaries.isEmpty, !isLoading, !(onlyIfChanged && unreadable != nil) { isLoading = true }
        defer { if isLoading { isLoading = false } }
        final class ResultBox: @unchecked Sendable {
            var raw: EnrichRawSnapshot?
            var bundle: SummariesBundle?
            var fingerprint: FileFingerprint?
            var pendingFingerprint: FileFingerprint?
            var playingFingerprint: FileFingerprint?
            var digest: LibraryDigest?
            var base: ReloadBase?
            var parseFailed = false
            var unreadable: UnreadableLibrary?
            // 基线埋点(临时,见 LyricsManagerBaseline)——分段耗时在 detached 闭包里量,
            // 借这个盒子捎回 MainActor 一起打一条日志。
            var bytes = 0
            var readMS = 0.0
            var parseMS = 0.0
            var buildMS = 0.0
        }
        let box = ResultBox()
        // 在进 Task.detached 之前取好:lyricsDir 读的是 FeatureSettingsStore.shared(MainActor),detached 闭包跑在
        // 后台线程,不能在里面同步访问它。真正的目录枚举(I/O)在 buildSummaries 里、也就是后台跑。
        let lyricsDir = Self.lyricsDir
        await Task.detached(priority: .userInitiated) {
            box.fingerprint = Self.fileFingerprint(cacheURL)
            var snapshot = Self.loadSlimSnapshot(cacheURL: cacheURL)
            box.readMS = snapshot.readMS
            box.parseMS = snapshot.parseMS
            box.bytes = snapshot.bytes
            guard var obj = snapshot.obj else {
                box.parseFailed = snapshot.parseFailed
                box.unreadable = UnreadableLibrary(outcome: snapshot.parseFailed ? .damaged : .unreadable,
                                                   keepsLyricsFiles: !LyricsBackupStore.hasNoLyricsFiles(in: lyricsDir),
                                                   hasBackups: !LyricsBackupStore.autoSnapshots().isEmpty)
                return
            }
            snapshot.obj = nil
            let encoded = snapshot.encoded ?? [:]
            snapshot.encoded = nil
            // 比整份新的待落盘条目、单条快照叠上去(见 EnrichPendingEntries / PlayingEntrySnapshot):整份最多攒 30 分钟才落盘。
            // 两份都新时先叠旧的那份,同一条以后写的为准。
            let cacheMTime = box.fingerprint?.mtime
            box.pendingFingerprint = Self.fileFingerprint(EnrichPendingEntries.url)
            box.playingFingerprint = Self.fileFingerprint(PlayingEntrySnapshot.url)
            let pendingMTime = box.pendingFingerprint?.mtime
            let playingMTime = box.playingFingerprint?.mtime
            let pending = PlayingEntrySnapshot.supersedes(snapshotMTime: pendingMTime, cacheMTime: cacheMTime)
                ? EnrichPendingEntries.read() : nil
            let playing = PlayingEntrySnapshot.supersedes(snapshotMTime: playingMTime, cacheMTime: cacheMTime)
                ? PlayingEntrySnapshot.read() : nil
            let playingLast = (playingMTime ?? .distantPast) >= (pendingMTime ?? .distantPast)
            if !playingLast, let playing { obj[playing.key] = playing.entry }
            for (k, v) in pending ?? [:] { obj[k] = v }
            if playingLast, let playing { obj[playing.key] = playing.entry }
            var overlaid = Set((pending ?? [:]).keys.map(Self.nativeKey))
            if let playing { overlaid.insert(Self.nativeKey(playing.key)) }
            let tBuild = CFAbsoluteTimeGetCurrent()
            // summaries 的构建+排序也在后台做掉(别挪回 MainActor 同步跑,每次开窗/激活要吃几十到一二百 ms
            // 主线程),主线程只收结果赋值。
            let bundle = Self.buildSummaries(from: obj, lyricsDir: lyricsDir)
            box.bundle = bundle
            box.digest = Self.digest(bundle.summaries, fingerprint: box.fingerprint)
            box.buildMS = LyricsManagerBaseline.ms(since: tBuild)
            // 摘要建好了,主歌词不用整份留着(约 40 MB),点开哪一首 hydrate 再从正文小文件补(EnrichCacheSlim.dropMainLyrics)。
            // 别的条目直接存索引里切出来的那段字节,不解了再编。
            box.raw = EnrichRawSnapshot.assemble(entries: obj, encoded: encoded, reencode: overlaid)
            if let fingerprints = snapshot.fingerprints {
                box.base = ReloadBase(fingerprints: fingerprints, overlaidKeys: overlaid, borrow: bundle.borrow)
            }
        }.value
        if let snapshot = box.raw, let bundle = box.bundle {
            replaceSnapshot(raw: snapshot, base: box.base)
            lastLoadedFingerprint = box.fingerprint
            loadedOverlayFingerprints = (box.pendingFingerprint, box.playingFingerprint)
            isReleased = false
            if loadError != nil { loadError = nil }
            clearUnreadable()
            damagedFingerprint = nil
            applySummaries(bundle)
            setLibraryDigest(box.digest)
            scheduleReleaseIfUnheld()
            LyricsManagerBaseline.logReload(
                bytes: box.bytes, count: snapshot.count,
                readMS: box.readMS, parseMS: box.parseMS, buildMS: box.buildMS,
                totalMS: LyricsManagerBaseline.ms(since: reloadStart))
        } else {
            replaceSnapshot(raw: EnrichRawSnapshot(), base: nil)
            lastLoadedFingerprint = nil
            // 内存里没有可用快照(见 isReleased 的注释):删除按传入的 key 交给引擎,不按空的 raw 算成「没有可删的」。
            isReleased = true
            let message = box.parseFailed ? L10n.t("解析本地记录文件失败") : L10n.t("读取本地记录文件失败")
            if loadError != message { loadError = message }
            if unreadable != box.unreadable { unreadable = box.unreadable }
            damagedFingerprint = box.parseFailed ? box.fingerprint : nil
            // raw 是空的,不用为了建一份空列表去列举整个歌词目录。
            applySummaries(SummariesBundle(summaries: [], albumDisplayMap: [:], distinctArtists: [], distinctAlbums: []))
            setLibraryDigest(nil)
        }
    }

    /// 读成功了。原来是读不了的,顺带重启引擎(见 `needsEngineRestartOnceReadable`),不然列表回来了、改动却一直存不进去。
    private func clearUnreadable() {
        guard let was = unreadable else { return }
        unreadable = nil
        guard was.outcome.needsEngineRestartOnceReadable else { return }
        logger.notice("library readable again, restarting the engine so it loads the cache")
        Task { _ = await EngineRestartCoordinator.shared.requestRestart() }
    }

    /// 增量补读一次的结果,在后台算好、回主线程一次换上。
    private struct IncrementalResult: Sendable {
        var raw: EnrichRawSnapshot
        /// nil = 列表一行都没变(碰到的条目只改了列表不显示的字段),不发布。
        var bundle: SummariesBundle?
        var digest: LibraryDigest?
        var base: ReloadBase
        var fingerprint: FileFingerprint?
        var pendingFingerprint: FileFingerprint?
        var playingFingerprint: FileFingerprint?
        var touched: Int
        var rebuilt: Int
        var rowsChanged: Int
        var diffMS: Double
    }

    /// 被动补读只解码变了的那几条(见 `ReloadBase`)。返回 false = 这次做不了(索引比主缓存旧、切不开、改得太多……),
    /// 调用方接着整份读。
    private func reloadIncrementally(base: ReloadBase, start: CFAbsoluteTime) async -> Bool {
        let cacheURL = Self.cacheURL
        let lyricsDir = Self.lyricsDir
        let previousRaw = raw
        let previousSummaries = summaries
        final class Box: @unchecked Sendable { var result: IncrementalResult? }
        let box = Box()
        await Task.detached(priority: .userInitiated) {
            box.result = Self.incrementalReload(base: base, raw: previousRaw, summaries: previousSummaries,
                                                cacheURL: cacheURL, lyricsDir: lyricsDir)
        }.value
        guard let result = box.result else { return false }
        replaceSnapshot(raw: result.raw, base: result.base)
        lastLoadedFingerprint = result.fingerprint
        loadedOverlayFingerprints = (result.pendingFingerprint, result.playingFingerprint)
        isReleased = false
        if loadError != nil { loadError = nil }
        clearUnreadable()
        damagedFingerprint = nil
        if let bundle = result.bundle {
            applySummaries(bundle)
            setLibraryDigest(result.digest)
        } else if var digest = libraryDigest {
            // 列表没变,统计数也没变;记上这一版的指纹,设置页「歌词库」卡不用为它再来补读。
            digest.fingerprint = result.fingerprint
            setLibraryDigest(digest)
        }
        scheduleReleaseIfUnheld()
        LyricsManagerBaseline.logIncrementalReload(
            touched: result.touched, rebuilt: result.rebuilt, rowsChanged: result.rowsChanged, count: result.raw.count,
            diffMS: result.diffMS, totalMS: LyricsManagerBaseline.ms(since: start))
        return true
    }

    /// `reloadIncrementally` 的后台那一步:按校验值比出索引里改了、新增、删掉的条目,连同上次和这次叠上去的条目
    /// 一起算「碰到的」;只给碰到的那几行重建摘要(借名表因此变了的槽位里那几行也重建),别的行沿用原来的对象,
    /// 再整表重排、重建索引。结果跟对这一版整份读一样,只有没碰到的行沿用上次列的歌词文件修改时间。
    private nonisolated static func incrementalReload(
        base: ReloadBase, raw previousRaw: EnrichRawSnapshot, summaries previous: [Summary], cacheURL: URL, lyricsDir: URL
    ) -> IncrementalResult? {
        let tDiff = CFAbsoluteTimeGetCurrent()
        guard let fingerprint = fileFingerprint(cacheURL), let data = freshIndexData(cacheURL: cacheURL) else { return nil }
        let pendingFingerprint = fileFingerprint(EnrichPendingEntries.url)
        let playingFingerprint = fileFingerprint(PlayingEntrySnapshot.url)
        let pending = PlayingEntrySnapshot.supersedes(snapshotMTime: pendingFingerprint?.mtime, cacheMTime: fingerprint.mtime)
            ? EnrichPendingEntries.read() : nil
        let playing = PlayingEntrySnapshot.supersedes(snapshotMTime: playingFingerprint?.mtime, cacheMTime: fingerprint.mtime)
            ? PlayingEntrySnapshot.read() : nil
        var overlaid = Set((pending ?? [:]).keys.map(nativeKey))
        if let playing { overlaid.insert(nativeKey(playing.key)) }
        let unlaid = base.overlaidKeys.subtracting(overlaid)
        guard let changes = EnrichIndexDiff.rawChanges(data, since: base.fingerprints, alsoExtract: unlaid),
              fileFingerprint(cacheURL)?.mtime == fingerprint.mtime else { return nil }
        // 碰到的条目:索引里改了 / 新增 / 删掉的,上次叠着、这次不叠了的(换回索引里那条,索引里没有就删),这次叠上去的。
        var touched: [String: [String: Any]?] = [:]
        for (key, bytes) in changes.changed.merging(changes.extracted, uniquingKeysWith: { a, _ in a }) {
            guard let entry = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] else { return nil }
            touched[key] = .some(entry)
        }
        for key in changes.removed.union(unlaid) where touched[key] == nil { touched[key] = .some(nil) }
        let playingLast = (playingFingerprint?.mtime ?? .distantPast) >= (pendingFingerprint?.mtime ?? .distantPast)
        if !playingLast, let playing { touched[nativeKey(playing.key)] = .some(playing.entry) }
        for (k, v) in pending ?? [:] { touched[nativeKey(k)] = .some(v) }
        if playingLast, let playing { touched[nativeKey(playing.key)] = .some(playing.entry) }
        let diffMS = LyricsManagerBaseline.ms(since: tDiff)

        var newRaw = previousRaw
        for (key, entry) in touched { newRaw[key] = entry.map(EnrichCacheSlim.droppingMainLyrics) }

        // 借名:碰到的条目改了自己的 canonical(或增删)才重算借名表;表里变了的槽位里、没有自己 canonical 的行也要重建。
        var borrow = base.borrow
        var normCache: [String: String] = [:]
        func norm(_ s: String) -> String {
            if let v = normCache[s] { return v }
            let v = toSimplified(s).lowercased()
            normCache[s] = v
            return v
        }
        var parts: [String: (artist: String, title: String, album: String)] = [:]
        var inputsChanged = false
        for (key, entry) in touched {
            let split = entry == nil ? nil : splitKey(key)
            parts[key] = split
            let slot = split.flatMap { CanonicalArtistBorrow.slotKey(artist: $0.artist, album: $0.album, key: norm) }
            borrow.slots[key] = slot
            let input = CanonicalArtistBorrow.input(slot: slot, canonical: entry?["canonical_artist"] as? String ?? "", key: norm)
            if borrow.inputs[key] != input {
                borrow.inputs[key] = input
                inputsChanged = true
            }
        }
        var rebuildKeys = Set<String>()
        if inputsChanged {
            borrow.table = CanonicalArtistBorrow.table(borrow.inputs.values)
            let changedSlots = Set(borrow.table.keys).union(base.borrow.table.keys)
                .filter { borrow.table[$0] != base.borrow.table[$0] }
            if !changedSlots.isEmpty {
                for (key, slot) in borrow.slots where touched[key] == nil && borrow.inputs[key] == nil
                    && changedSlots.contains(slot) {
                    rebuildKeys.insert(key)
                }
            }
        }

        // 歌词文件修改时间:碰到的少就逐条看这几条的文件,多了还是整个目录列一遍。
        let listedDates: [String: Date]? = touched.count > 300 ? lyricsFileModificationDates(in: lyricsDir) : nil
        func updatedAt(_ key: String) -> Date? {
            if let listedDates {
                return listedDates[EnrichCacheKeys.sanitizeFilename(key).lowercased()]
                    ?? listedDates[EnrichCacheKeys.disambiguatedName(forKey: key).lowercased()]
            }
            return lyricsFileModificationDate(forKey: key, in: lyricsDir)
        }
        var items: [Summary] = []
        items.reserveCapacity(previous.count + touched.count)
        var replaced: [String: Summary] = [:]
        for s in previous {
            if touched[s.key] != nil || rebuildKeys.contains(s.key) {
                replaced[s.key] = s
                continue
            }
            items.append(s)
        }
        // 重建出来的跟原来那行一样就沿用原来的对象。
        var rowsChanged = 0
        func keep(_ fresh: Summary) {
            if let old = replaced.removeValue(forKey: fresh.key), Summary.sameContent(old, fresh) {
                items.append(old)
            } else {
                items.append(fresh)
                rowsChanged += 1
            }
        }
        for (key, entry) in touched {
            guard let entry, let split = parts[key] ?? nil else { continue }
            keep(makeSummary(key: key, parts: split, entry: entry,
                             canonical: resolvedCanonical(entry: entry, slot: borrow.slots[key], table: borrow.table),
                             lyricsUpdatedAt: updatedAt(key)))
        }
        for key in rebuildKeys {
            guard let entry = newRaw[key], let split = splitKey(key) else { continue }
            keep(makeSummary(key: key, parts: split, entry: entry,
                             canonical: resolvedCanonical(entry: entry, slot: borrow.slots[key], table: borrow.table),
                             lyricsUpdatedAt: replaced[key]?.lyricsUpdatedAt))
        }
        // 剩下的是这一版里没有了的行。
        rowsChanged += replaced.count
        var bundle: SummariesBundle?
        if rowsChanged > 0 {
            var assembled = assemble(items)
            assembled.borrow = borrow
            bundle = assembled
        }
        return IncrementalResult(
            raw: newRaw, bundle: bundle, digest: bundle.map { digest($0.summaries, fingerprint: fingerprint) },
            base: ReloadBase(fingerprints: changes.fingerprints, overlaidKeys: overlaid, borrow: borrow),
            fingerprint: fingerprint, pendingFingerprint: pendingFingerprint, playingFingerprint: playingFingerprint,
            touched: touched.count, rebuilt: rebuildKeys.count, rowsChanged: rowsChanged, diffMS: diffMS)
    }

    private nonisolated static func digest(_ summaries: [Summary], fingerprint: FileFingerprint?) -> LibraryDigest {
        LibraryDigest(counts: LyricsLibraryStats.counts(summaries),
                      retryable: summaries.filter(Self.isFillSweepRetryable).count,
                      fingerprint: fingerprint)
    }

    /// 「保存修改」核对之前调:整份缓存、待落盘条目、单条快照里有一份跟这份快照读进来时不一样就重读(先试增量),拿盘上此刻的
    /// 内容去核对、去补没改的几格(LyricsEditConflict)。轮询那条 `reload(onlyIfChanged: true)` 不为单条快照里已在列表里的
    /// 那首整份重读,编辑的又常是正在放的这首,靠它会拿着旧快照去比。
    public func reloadIfStale() async {
        let stale = isReleased
            || Self.fileFingerprint(Self.cacheURL) != lastLoadedFingerprint
            || Self.fileFingerprint(EnrichPendingEntries.url) != loadedOverlayFingerprints.pending
            || Self.fileFingerprint(PlayingEntrySnapshot.url) != loadedOverlayFingerprints.playing
        guard stale else { return }
        await reloadAfterEdit()
    }

    /// 保存前发现这次修改不能存(改完没有歌词了、原来有时间轴改完一行时间戳都没有),没交给引擎:同一条红字,编辑缓冲原样留着。
    public func reportEditRejected(_ message: String) {
        editError = message
    }

    /// 保存前发现用户改过的那几格盘上也变了(LyricsEditConflict),没交给引擎:跟写入失败同一条红字,编辑缓冲原样留着。
    public func reportEditConflict() {
        editError = L10n.t("这首歌曲的歌词在编辑期间已更新，本次修改未保存；修改内容仍保留在编辑框中，放弃修改后重新编辑将打开最新版本")
    }

    /// 整份缓存没变时还要重读的两种情况:待落盘条目比整份新、又换了一版,而且改到了列表行的状态(新歌、有没有词这些,
    /// 见 `EnrichPendingEntries.changesListedRows`;预取、补空扫描约几秒就写一版,整份最多攒 30 分钟);单条快照比整份新、
    /// 里面那首还不在列表里(新歌首次解析)。同一版只看一次;单条快照里已经在列表里的那首不为它整份重读(一首歌里快照要写
    /// 好几次,整份重读一次近 1 秒)。待落盘文件最多 200 条带正文的条目,在后台读。轮询多久问一次由调用方定
    /// (LyricsManagerRefresh)。见 11 章决策 127。
    private func overlayChanged(cacheFingerprint: FileFingerprint) async -> Bool {
        if let pending = Self.fileFingerprint(EnrichPendingEntries.url), pending != lastSeenPendingFingerprint,
           PlayingEntrySnapshot.supersedes(snapshotMTime: pending.mtime, cacheMTime: cacheFingerprint.mtime) {
            lastSeenPendingFingerprint = pending
            let entries = await Task.detached(priority: .utility) { EnrichPendingEntries.read() }.value
            if let entries, EnrichPendingEntries.changesListedRows(entries, listed: { self.raw[$0] }) {
                return true
            }
        }
        guard let snap = Self.fileFingerprint(PlayingEntrySnapshot.url), snap != lastSeenSnapshotFingerprint,
              PlayingEntrySnapshot.supersedes(snapshotMTime: snap.mtime, cacheMTime: cacheFingerprint.mtime) else { return false }
        lastSeenSnapshotFingerprint = snap
        guard let key = PlayingEntrySnapshot.read()?.key else { return false }
        return !raw.contains(key)
    }

    /// 设置页「歌词库」卡进页面、轮询时调:缓存文件跟上次算统计时一样就什么都不做(不读盘),变了才 reload。
    /// 只比整份缓存:正在播放、待落盘那几份叠加文件播放时一直在改写,算进来几乎每次都要重新解析整份缓存,
    /// 它们只差几首歌,等引擎整份落盘时跟着更新(14 章决策 96)。
    func refreshLibraryDigest() async {
        if let digest = libraryDigest, let fingerprint = digest.fingerprint,
           fingerprint == Self.fileFingerprint(Self.cacheURL) {
            return
        }
        await reload(onlyIfChanged: true)
    }

    // nonisolated——从 reload() 里的 Task.detached 闭包(非 MainActor 上下文)调用,
    // 这两个纯函数只碰 FileManager/URL,不touch 任何 actor 隔离状态,标 nonisolated
    // 避免编译器在严格并发检查下要求这里额外 await。
    private nonisolated static func fileSizeBytes(_ url: URL) -> Int64 {
        Int64(FileIO.fileStat(url)?.size ?? 0)
    }

    private nonisolated static func directorySizeBytes(_ dir: URL) -> Int64 {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        return urls.reduce(Int64(0)) { total, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            return total + Int64(size)
        }
    }

    /// 把缓存条目里的 lyrics_decision 子字典解回结构体。整个文件是 JSONSerialization
    /// 读进来的字典,这一个字段单独走一遍 JSONDecoder —— 结构嵌套了两层(候选表里还有
    /// 得分明细),手工逐键取值会写出一屏 as? 阶梯。解不出来(老条目没有/以后格式变了)
    /// 一律 nil,不影响其余字段。
    private static func decodeDecision(_ value: Any?) -> LyricsResolutionDecision? {
        guard let dict = value as? [String: Any],
              let data = SafeSerialization.jsonData(dict) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(LyricsResolutionDecision.self, from: data)
    }

    // key 的拼法是引擎那边的 "歌手|歌名|专辑"(见 lyrimuse-engine/enrich.go 的 enrichKey)。
    // 只按前两个 "|" 分,专辑名里偶尔出现的 "|" 不会把切分打乱(艺人/歌名本身含 "|"
    // 这种更罕见的情况不额外处理)。
    // nonisolated:纯字符串切分,buildSummaries 在后台构建线程也要调。
    private nonisolated static func splitKey(_ key: String) -> (artist: String, title: String, album: String)? {
        let parts = key.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else { return nil }
        return (parts[0], parts[1], parts[2])
    }

    // nonisolated:buildSummaries 在后台构建线程调。JSONSerialization 解出来的非 ASCII 字符串是桥接的 NSString,哈希、
    // 比较每个字都走一次 objc 消息;key 要当列表 id、选中集合和各个索引的键,在这里整批转成原生。别只转查找的那一方:
    // 一边原生、一边桥接,相等比较更慢(见 11 章决策 94)。
    private nonisolated static func nativeKey(_ key: String) -> String {
        var native = key
        native.makeContiguousUTF8()
        return native
    }

    /// 条目里的一段正文,同样转成原生的:详情页拿到之后要拆行、比较、算指纹,桥接的那份每一遍都慢几十倍。没有时为空。
    private nonisolated static func nativeText(_ value: Any?) -> String {
        nativeKey(value as? String ?? "")
    }

    /// summaries 及其派生物(归并字典/筛选下拉候选)的一次性构建结果。
    private struct SummariesBundle {
        var summaries: [Summary]
        var albumDisplayMap: [String: String]
        var distinctArtists: [LyricsManagerFacet]
        var distinctAlbums: [LyricsManagerFacet]
        var sourceCounts: [String: Int] = [:]
        var looseKeyIndex: [String: String] = [:]
        var summaryIndex: [String: Int] = [:]
        /// 条目里出现过、但不在 `LyricsSource` 里的来源:播放器自带的那份歌词(KKBOX、Spotify)。
        var extraSources: [String] = []
        var songVersionCounts: [String: Int] = [:]
        /// 借名那一份跨条目的状态,增量补读接着用(见 `ReloadBase`)。
        var borrow = BorrowState()
    }

    /// 把一份构建结果发布出去。跟 buildSummaries 拆开:构建是纯函数,在 reload 的后台任务里跑;
    /// 发布必须在 MainActor。
    private func applySummaries(_ bundle: SummariesBundle) {
        let old = BackgroundRelease(summaries, albumDisplayMap, distinctArtists, distinctAlbums, looseKeyIndex, summaryIndex, songVersionCounts)
        summaries = bundle.summaries
        summariesGeneration &+= 1
        albumDisplayMap = bundle.albumDisplayMap
        distinctArtists = bundle.distinctArtists
        distinctAlbums = bundle.distinctAlbums
        sourceCounts = bundle.sourceCounts
        looseKeyIndex = bundle.looseKeyIndex
        summaryIndex = bundle.summaryIndex
        songVersionCounts = bundle.songVersionCounts
        if extraSources != bundle.extraSources { extraSources = bundle.extraSources }
        old.inBackground()
    }

    /// 换上另一份原样内容;旧的几万段字节交后台析构(15 章决策 218)。
    private func replaceSnapshot(raw next: EnrichRawSnapshot, base: ReloadBase?) {
        let old = BackgroundRelease(raw, reloadBase)
        raw = next
        reloadBase = base
        old.inBackground()
    }

    /// 界面开始看这份快照(见 `snapshotHolders`)。取消正在倒数的清理。
    public func holdSnapshot(_ holder: String) {
        snapshotHolders.insert(holder)
        releaseTask?.cancel()
        releaseTask = nil
    }

    /// 界面不看了;最后一个走掉 `releaseDelay` 之后清快照(期间又有人来就作罢)。
    public func releaseSnapshot(_ holder: String) {
        snapshotHolders.remove(holder)
        scheduleReleaseIfUnheld()
    }

    /// 没人握着就排一次延时清理。读盘 / 写盘完成时也调:歌词窗口、「搜索歌词」小窗、设置页批量锁定这些入口
    /// 不握快照,自己 reload 一下就改,读进来的快照不能因此一直留着。
    private func scheduleReleaseIfUnheld() {
        guard snapshotHolders.isEmpty, releaseTask == nil else { return }
        releaseTask = Task { [weak self] in
            try? await Task.sleep(for: Self.releaseDelay)
            guard !Task.isCancelled else { return }
            await self?.dropSnapshotIfIdle()
        }
    }

    /// 等在飞的读盘跑完再清;有人重新握住、或还有交给引擎还没回来的改动就不清。清完把列表一起清空(没人在看),
    /// 并把 `lastLoadedFingerprint` 置空 —— 否则下一次 `reload(onlyIfChanged:)` 会以为快照还在、直接跳过。
    ///
    /// 等读盘要等到**没有**在飞的为止,再清 releaseTask:等的时候又起了一次读盘的话,那次读盘收尾时的
    /// scheduleReleaseIfUnheld 看到 releaseTask 还在就不会重新排,这里要是见到在飞的就放弃,快照就一直留着了。
    private func dropSnapshotIfIdle() async {
        // 等完顺手清掉已完成的引用,理由见 reload 里同一个循环 —— 不清会在主线程上空转卡死。
        while let r = inFlightReload {
            await r.value
            if inFlightReload == r { inFlightReload = nil }
        }
        releaseTask = nil
        guard !Task.isCancelled, snapshotHolders.isEmpty,
              editsInFlight == 0, !isReleased else { return }
        let count = raw.count
        replaceSnapshot(raw: EnrichRawSnapshot(), base: nil)
        lastLoadedFingerprint = nil
        isReleased = true
        applySummaries(SummariesBundle(summaries: [], albumDisplayMap: [:], distinctArtists: [], distinctAlbums: []))
        // 刚放掉的是几十万个小块;不催一下,分配器会把空出来的页攥在手里,footprint 不降。要等后台真放完再催。
        BackgroundRelease.afterPending { _ = malloc_zone_pressure_relief(nil, 0) }
        logger.notice("snapshot released (\(count, privacy: .public) entries)")
    }

    private struct SlimSnapshot {
        var obj: [String: [String: Any]]?
        /// 读的是索引时,每条 value 的原文和这一版的校验值表(`EnrichIndexDiff.split`);读的是主缓存时为 nil。
        var encoded: [String: Data]?
        var fingerprints: EnrichIndexDiff.Fingerprints?
        /// obj 为 nil 时:true = 读到了但解不开,false = 读不出来。只带标志不带文案:这里跑在后台线程,
        /// L10n.t 的缓存没有加锁,文案回主线程再取。
        var parseFailed = false
        var bytes = 0
        var readMS = 0.0
        var parseMS = 0.0
    }

    /// 「歌词管理」的内存快照是**精简条目**(见 `EnrichCacheSlim`):优先直接解引擎写好的精简索引
    /// (约 32 MB;主缓存 107 MB,整份解开常驻 500 MB 以上);索引不在 / 比主缓存旧 / 老格式,就解主缓存再逐条精简。
    ///
    /// 索引必须**不比主缓存旧**:引擎每次保存先写主缓存、再写索引,中间约半秒。正赶上这半秒
    /// (主缓存 3 秒内刚写过、旧索引还在)就等一等索引,不急着去解整份主缓存。
    private nonisolated static func loadSlimSnapshot(cacheURL: URL) -> SlimSnapshot {
        var out = SlimSnapshot()
        let indexURL = LyrimusePaths.configFile(EnrichCacheReader.indexFileName)
        for attempt in 0..<8 {
            guard let main = fileFingerprint(cacheURL)?.mtime, let idx = fileFingerprint(indexURL)?.mtime else { break }
            if idx >= main {
                let tRead = CFAbsoluteTimeGetCurrent()
                guard let data = FileIO.read(indexURL) else { break }
                out.readMS = LyricsManagerBaseline.ms(since: tRead)
                let tParse = CFAbsoluteTimeGetCurrent()
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]],
                   EnrichCacheSlim.indexHasFields(obj),
                   fileFingerprint(cacheURL)?.mtime == main { // 解的这段时间主缓存没被换掉
                    if let split = EnrichIndexDiff.split(data) {
                        out.encoded = split.values
                        out.fingerprints = split.fingerprints
                    }
                    out.parseMS = LyricsManagerBaseline.ms(since: tParse)
                    out.bytes = data.count
                    out.obj = obj
                    return out
                }
                break
            }
            guard attempt < 7, Date().timeIntervalSince(main) < 3 else { break }
            Thread.sleep(forTimeInterval: 0.4)
        }
        // 全新安装、引擎还没写过缓存:库是空的,不是读失败,别亮红字。
        let exists = FileManager.default.fileExists(atPath: cacheURL.path)
        let tRead = CFAbsoluteTimeGetCurrent()
        let data = exists ? FileIO.read(cacheURL) : nil
        out.readMS = LyricsManagerBaseline.ms(since: tRead)
        out.bytes = data?.count ?? 0
        let tParse = CFAbsoluteTimeGetCurrent()
        let obj = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: [String: Any]] }
        switch LyricsLibraryReadOutcome.resolve(exists: exists, read: data != nil, parses: obj != nil) {
        case .absent:
            out.obj = [:]
            return out
        case .unreadable:
            return out
        case .damaged:
            out.parseFailed = true
            return out
        case .loaded:
            break
        }
        out.obj = obj?.mapValues(EnrichCacheSlim.slim)
        out.parseMS = LyricsManagerBaseline.ms(since: tParse)
        return out
    }

    /// 增量补读读的索引:要不比主缓存旧(同 `loadSlimSnapshot`,正赶上引擎写完主缓存、还没换索引那半秒就等一等)。
    /// 读不到、等不到是 nil,调用方整份读。
    private nonisolated static func freshIndexData(cacheURL: URL) -> Data? {
        let indexURL = LyrimusePaths.configFile(EnrichCacheReader.indexFileName)
        for attempt in 0..<8 {
            guard let main = fileFingerprint(cacheURL)?.mtime, let idx = fileFingerprint(indexURL)?.mtime else { return nil }
            if idx >= main { return FileIO.read(indexURL) }
            guard attempt < 7, Date().timeIntervalSince(main) < 3 else { return nil }
            Thread.sleep(forTimeInterval: 0.4)
        }
        return nil
    }

    private nonisolated static func loadBody(forKey key: String) -> EnrichCacheBody? {
        let url = LyrimusePaths.configFile(EnrichCacheSlim.bodiesDirectoryName)
            .appendingPathComponent(DecisionSidecar.fileName(forKey: key))
        guard let data = FileIO.read(url) else { return nil }
        return FileIO.decodeJSON(EnrichCacheBody.self, from: data, source: url)
    }

    /// 在哪一版主缓存里确认过「这几条也是精简的,正文补不回来」,见 hydrate。
    private var leanInMainCache: (fingerprint: FileFingerprint?, keys: Set<String>) = (nil, [])

    /// 用到这一条的正文之前把它补成完整条目(见 `EnrichCacheSlim`)。先读正文小文件;对不上(引擎还没
    /// 重写 / 文件缺了)就回主缓存取这一条 —— 那要解一遍整份主缓存,只在这种少见情况下付。
    /// - Returns: false = 补不回来(主缓存也读不了),调用方别拿缺正文的条目去改、去写。
    @discardableResult
    private func hydrate(_ key: String, fallbackToMainCache: Bool = true) -> Bool {
        guard let entry = raw[key], EnrichCacheSlim.isSlim(entry) else { return true }
        if let body = Self.loadBody(forKey: key),
           let full = EnrichCacheSlim.hydrate(entry, body: body) ?? EnrichCacheSlim.adoptNewerBody(entry, body: body) {
            raw[key] = full
            return true
        }
        guard fallbackToMainCache else { return false }
        // 这份主缓存(按文件指纹认)已经解过一遍、确认这一条在里面也是精简的:再解一遍结果一样,
        // 白在主线程上付一次整份(几十到一百多 MB)解析。主缓存一换(引擎重写了)就重新试。
        let mainFingerprint = Self.fileFingerprint(Self.cacheURL)
        if mainFingerprint != nil, mainFingerprint == leanInMainCache.fingerprint, leanInMainCache.keys.contains(key) {
            return false
        }
        logger.notice("hydrate: lyrics body file missing or damaged, reading the main cache")
        guard let data = FileIO.read(Self.cacheURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else {
            loadError = L10n.t("读取本地记录文件失败")
            return false
        }
        // 这一版主缓存里所有精简的条目一次记下(解的这段时间主缓存没被换掉才记):同一首歌的几条、别的几首正文小文件
        // 也缺的,不用各自再解一遍整份。
        if mainFingerprint != nil, Self.fileFingerprint(Self.cacheURL) == mainFingerprint {
            leanInMainCache = (mainFingerprint, Set(obj.lazy.filter { EnrichCacheSlim.isSlim($0.value) }.map(\.key)))
        }
        // 主缓存里这一条也是精简的(新版引擎就这么写),或者主缓存里根本没有这一条(只在待落盘条目 / 单条快照里):
        // 正文只在那个读不到的小文件里,补不回来。如实返回 false,别让调用方拿缺正文的条目当完整的用 ——
        // 拿空正文去填编辑框再存回去,会把歌词、译文、罗马音一起清掉。
        guard let fromMain = obj[key], !EnrichCacheSlim.isSlim(fromMain) else {
            logger.notice("hydrate: main cache entry is lean too or missing, lyrics body unavailable")
            if mainFingerprint != nil {
                if leanInMainCache.fingerprint != mainFingerprint { leanInMainCache = (mainFingerprint, []) }
                leanInMainCache.keys.insert(key)
            }
            return false
        }
        raw[key] = EnrichCacheSlim.restoreBodies(entry, from: fromMain)
        return true
    }

    /// 扫一遍歌词目录,得到「折叠后的文件基名 → 该组各个文件里最新的 mtime」。
    ///
    /// **一次目录枚举、批量取属性**,不逐条 stat:后者要么 O(n) 次系统调用,要么(如果按
    /// key 现推文件名)撞上「这个 key 有没有别的 key 折叠后同名」那个每次都扫全 `raw.keys` 的 O(n²)。
    /// 几千个文件全 stat 一遍也要二十来 ms,这条路径比它更省,且只做一次。
    ///
    /// 取四个后缀里**最新**的那个,而不是只看主 `.lrc`:译文/罗马音/逐字时间轴后来补上
    /// 也是这条记录真的变了,用户按「更新时间」找的就是"最近动过什么"。
    ///
    /// 键要**折叠成小写**:同一个 key 可能对应普通名或带哈希后缀的消歧名(见引擎的
    /// exportLyricsFilesMatching),而 macOS 默认的文件系统大小写不敏感 —— 折叠后两种形态都能被调用方用
    /// 两次 O(1) 查找命中,不必在这里反推是哪一种。
    private nonisolated static func lyricsFileModificationDates(in dir: URL) -> [String: Date] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]) else { return [:] }
        var dates: [String: Date] = [:]
        dates.reserveCapacity(entries.count)
        for url in entries {
            let name = url.lastPathComponent
            // 后缀要**从长到短**匹配:".tr.lrc" 也以 ".lrc" 结尾,先撞上 ".lrc" 会把基名
            // 切成 "xxx.tr",跟主文件分成两组、两边都算错。
            guard let suffix = Self.lyricsFileSuffixesLongestFirst.first(where: { name.hasSuffix($0) })
            else { continue }
            let base = String(name.dropLast(suffix.count)).lowercased()
            guard !base.isEmpty,
                  let date = try? url.resourceValues(forKeys: [.contentModificationDateKey])
                      .contentModificationDate
            else { continue }
            if let known = dates[base], known >= date { continue }
            dates[base] = date
        }
        return dates
    }

    /// 一条的歌词文件里最新的修改时间,口径同 `lyricsFileModificationDates`:先认普通名那一组,一个文件都没有再认消歧名那一组。
    /// 增量补读只看碰到的那几条,不列整个目录。
    private nonisolated static func lyricsFileModificationDate(forKey key: String, in dir: URL) -> Date? {
        for base in [EnrichCacheKeys.sanitizeFilename(key), EnrichCacheKeys.disambiguatedName(forKey: key)] {
            var latest: Date?
            for suffix in EnrichCacheKeys.lyricsFileSuffixes {
                guard let date = FileIO.modificationDate(dir.appendingPathComponent(base + suffix)) else { continue }
                if latest.map({ date > $0 }) ?? true { latest = date }
            }
            if let latest { return latest }
        }
        return nil
    }

    /// 见 lyricsFileModificationDates 里那段「从长到短」的说明。
    private static let lyricsFileSuffixesLongestFirst =
        EnrichCacheKeys.lyricsFileSuffixes.sorted { $0.count > $1.count }

    /// - Parameter lyricsDir: 歌词导出目录的一次性快照:它来自 `FeatureSettingsStore.shared`(MainActor),
    ///   这个函数要在后台线程跑、不能在里面同步访问它,调用方在 MainActor 上取好传进来,目录枚举这段 I/O 留在这里跑。
    private nonisolated static func buildSummaries(
        from raw: [String: [String: Any]], lyricsDir: URL
    ) -> SummariesBundle {
        let lyricsFileDates = Self.lyricsFileModificationDates(in: lyricsDir)
        // 同一位歌手、同一张专辑的写法反复出现,归一化(繁简转换)按原串记住。
        var normCache: [String: String] = [:]
        func norm(_ s: String) -> String {
            if let v = normCache[s] { return v }
            let v = toSimplified(s).lowercased()
            normCache[s] = v
            return v
        }
        var borrow = BorrowState()
        var rows: [(key: String, parts: (artist: String, title: String, album: String), entry: [String: Any])] = []
        rows.reserveCapacity(raw.count)
        for (rawKey, entry) in raw {
            guard let parts = Self.splitKey(rawKey) else { continue }
            let key = Self.nativeKey(rawKey)
            rows.append((key, parts, entry))
            guard let slot = CanonicalArtistBorrow.slotKey(artist: parts.artist, album: parts.album, key: norm) else { continue }
            borrow.slots[key] = slot
            borrow.inputs[key] = CanonicalArtistBorrow.input(
                slot: slot, canonical: entry["canonical_artist"] as? String ?? "", key: norm)
        }
        borrow.table = CanonicalArtistBorrow.table(borrow.inputs.values)
        let items = rows.map { row in
            makeSummary(key: row.key, parts: row.parts, entry: row.entry,
                        canonical: resolvedCanonical(entry: row.entry, slot: borrow.slots[row.key], table: borrow.table),
                        // 两次 O(1) 查找:普通名、以及带哈希后缀的消歧名(引擎导出时 —— 到底
                        // 用哪个取决于有没有别的 key 折叠后同名,那个判断本身是 O(n),不能在这个
                        // 逐条循环里做)。都查不到 = 磁盘上没有这条的歌词文件。
                        lyricsUpdatedAt: lyricsFileDates[EnrichCacheKeys.sanitizeFilename(row.key).lowercased()]
                            ?? lyricsFileDates[EnrichCacheKeys.disambiguatedName(forKey: row.key).lowercased()])
        }
        var bundle = assemble(items)
        bundle.borrow = borrow
        return bundle
    }

    /// 列表里用的 canonical:自己有就用自己的,没有时按槽位查借名表(`CanonicalArtistBorrow.resolve` 的拆开版)。
    private nonisolated static func resolvedCanonical(entry: [String: Any], slot: String?, table: [String: String]) -> String {
        let own = entry["canonical_artist"] as? String ?? ""
        if !own.isEmpty { return own }
        return slot.flatMap { table[$0] } ?? ""
    }

    /// 一条的列表摘要。只读这一条和传进来的借名结果、歌词文件修改时间,整份读和增量补读共用。
    private nonisolated static func makeSummary(
        key: String, parts: (artist: String, title: String, album: String), entry: [String: Any],
        canonical: String, lyricsUpdatedAt: Date?
    ) -> Summary {
        // 四块正文有没有:精简条目看位图(EnrichCacheSlim),不去读正文。
        let bodyFields = EnrichCacheSlim.presentFields(entry)
        // 键里没有歌手时才用引擎认出来的歌手 / 专辑,规则同 InferredTrackIdentity(歌词窗口、悬浮歌词那几处显示位)。
        let inferredArtist = parts.artist.isEmpty
            ? (entry["inferred_artist"] as? String)?.trimmingCharacters(in: .whitespaces) ?? "" : ""
        let display = canonical.isEmpty ? (parts.artist.isEmpty ? inferredArtist : parts.artist) : canonical
        let listedAlbum = LocalPlaybackSource.albumOrListed(
            album: parts.album,
            youtubeMusicAlbum: (entry["youtube_music_album"] as? String)?.trimmingCharacters(in: .whitespaces) ?? "")
        let displayAlbum = listedAlbum.isEmpty && !inferredArtist.isEmpty
            ? (entry["inferred_album"] as? String)?.trimmingCharacters(in: .whitespaces) ?? "" : listedAlbum
        return Summary(
            key: Self.nativeKey(key),
            artist: parts.artist,
            canonicalArtist: canonical,
            inferredArtist: inferredArtist,
            // 优先 resolved_duration_secs:duration_secs 是引擎那边"只在当前为 0 才写"的粘性字段,第一次解析
            // 凑巧读到一个错的时长就永远冻结在那个错值上;resolved_duration_secs 每次自动匹配换上更好的候选都会
            // 同步刷新,永远反映"当前这份歌词是按多少秒校验选出来的"。这条 Summary 喂给"搜索候选歌词"弹窗当
            // 打分依据,用冻结的错值会让全部候选在时长匹配这两档(durationOff/sourceDurationOff)同时被重扣。
            // resolved_duration_secs 缺失(老条目/从没成功匹配过)才退回 duration_secs,
            // 两个都没有就是 0(打分跳过整个时长档,而不是被错误时长带偏)。
            durationSecs: (entry["resolved_duration_secs"] as? Double).flatMap { $0 > 0 ? $0 : nil }
                ?? entry["duration_secs"] as? Double ?? 0,
            title: parts.title,
            album: parts.album,
            displayAlbum: displayAlbum,
            isListedMV: displayAlbum.isEmpty && (entry["youtube_music_mv"] as? Bool ?? false),
            coverURL: ManagerCoverURL.from(entry),
            lyricsSource: entry["lyrics_source"] as? String ?? "",
            lyricsSourceURL: entry["lyrics_source_url"] as? String ?? "",
            lyricsCredit: LyricsCredit(json: entry[EnrichCacheSlim.hasMainLyrics(entry) ? "lyrics_credit" : "plain_lyrics_credit"]),
            hasWordTiming: bodyFields.contains(.yrc),
            isManual: entry["manual_lyrics"] as? Bool ?? false,
            manualOrigin: entry["lyrics_entity_origin"] as? String ?? "",
            sourceChoice: entry["lyrics_source_choice"] as? String ?? "",
            manualPickSHA: entry["manual_pick_sha"] as? String ?? "",
            isConfirmed: !((entry[LyricsConfirmation.entryKey] as? String) ?? "").isEmpty,
            lyricsTrSource: entry["lyrics_tr_source"] as? String ?? "",
            hasTranslation: bodyFields.contains(.tr),
            hasRomanization: bodyFields.contains(.roma),
            hasLyrics: EnrichCacheSlim.hasMainLyrics(entry),
            isInstrumental: entry["instrumental"] as? Bool ?? false,
            hasPlainTextFallback: bodyFields.contains(.plain),
            missReason: EnrichSourcePresence.missReason(entry: entry),
            sourcesRespondedCount: (entry["lyrics_sources_responded"] as? [Any])?.count ?? 0,
            isSearching: false, // 这一条来自 raw,真实存在;占位行的构造点在 LyricsManagerView
            hasDecision: entry["lyrics_decision"] != nil || entry["lyrics_decision_applied"] != nil,
            lyricsUpdatedAt: lyricsUpdatedAt,
            resolvedAt: EnrichLookupTime.latest(in: entry),
            normPrimaryArtist: toSimplified(primaryArtist(display)).lowercased(),
            normAlbum: toSimplified(displayAlbum).lowercased(),
            searchArtistLower: parts.artist.lowercased(),
            searchDisplayArtistLower: display.lowercased(),
            searchTitleLower: parts.title.lowercased(),
            searchAlbumLower: displayAlbum.lowercased(),
            reportedNames: SongVersions.reportedNames(entry: entry),
            songID: entry["song"] as? String ?? "",
            lyricsScore: entry["lyrics_score"] as? Int ?? 0,
            songLanguage: PreviewSongLanguage(engineCode: entry["song_language"] as? String ?? "")
        )
    }

    /// 整表排序、建各个索引和筛选候选。只读摘要上存好的字段,不再碰条目。
    private nonisolated static func assemble(_ unsorted: [Summary]) -> SummariesBundle {
        var items = unsorted
        // 排序键必须跟"列表上看到的那套分组"用**同一套归并规则**(canonical → primaryArtist → 折简体 + 小写),
        // 否则会出现"显示层合并了、排序层还按原始写法把同一张专辑劈成两半"(播放器把同一张专辑的曲目分别报成
        // 不同语言的歌手名、繁简两种专辑名)。归一化键在构建时预存进 Summary(normPrimaryArtist/normAlbum),
        // 比较器只做元组比较。
        //
        // 专辑归并键跟展示值分开:同一张专辑偶尔因歌词源候选写法大小写/繁简不一致而在 s.album 里长得不一样,
        // 排序/归并按归一化键走;展示名取排序后首见的原写法(albumDisplayMap),列表/详情/筛选下拉三处共用同一份。
        // 最后按 key 断平局:不然顺序跟着输入顺序(字典遍历、增量补读拼接)走,同一张专辑几种写法里「首见」的那个
        // (albumDisplayMap、筛选下拉)会随读盘方式翻来翻去。
        items.sort {
            ($0.normPrimaryArtist, $0.normAlbum, $0.title, $0.key) < ($1.normPrimaryArtist, $1.normAlbum, $1.title, $1.key)
        }
        // 归并展示名按排序后顺序首见。
        var albumMap: [String: String] = [:]
        var artistMap: [String: String] = [:]
        var looseIndex: [String: String] = [:]
        looseIndex.reserveCapacity(items.count)
        var summaryIndex: [String: Int] = [:]
        summaryIndex.reserveCapacity(items.count)
        let knownSources = Set(LyricsSource.allCases.map(\.rawValue))
        var extraSources: Set<String> = []
        for (index, s) in items.enumerated() {
            summaryIndex[s.key] = index
            if !s.lyricsSource.isEmpty, !knownSources.contains(s.lyricsSource) { extraSources.insert(s.lyricsSource) }
            if looseIndex[s.looseKey] == nil { looseIndex[s.looseKey] = s.key }
            if !s.displayAlbum.isEmpty, albumMap[s.normAlbum] == nil { albumMap[s.normAlbum] = s.displayAlbum }
            let rawArtist = primaryArtist(s.displayArtist)
            if !rawArtist.isEmpty, artistMap[s.normPrimaryArtist] == nil {
                artistMap[s.normPrimaryArtist] = rawArtist
            }
        }
        var songVersionCounts: [String: Int] = [:]
        for s in items {
            let song = s.songID
            if !song.isEmpty {
                songVersionCounts[song, default: 0] += 1
            }
        }
        return SummariesBundle(
            summaries: items,
            albumDisplayMap: albumMap,
            distinctArtists: LyricsManagerFacet.tally(items.lazy.map(\.normPrimaryArtist), titles: artistMap),
            distinctAlbums: LyricsManagerFacet.tally(items.lazy.map(\.normAlbum), titles: albumMap),
            sourceCounts: Dictionary(items.lazy.map { ($0.lyricsSource, 1) }, uniquingKeysWith: +),
            looseKeyIndex: looseIndex,
            summaryIndex: summaryIndex,
            extraSources: extraSources.sorted(),
            songVersionCounts: songVersionCounts
        )
    }

    /// 这条最近一次自动匹配成功时用的时长(`resolved_duration_secs`)。给「重新自动匹配」
    /// 当兜底——Summary.durationSecs 现在本身已经优先取这个字段(见
    /// buildSummaries 里那段注释),这里多数情况下会跟 summary.durationSecs 相等,只在
    /// 两个时长字段都还没写过(老条目/从没成功解析过)时才会一起是 0,那就只能不带时长
    /// 跑一轮(打分会跳过整个时长档,结果不代表自动决策)。
    public func resolvedDurationSecs(for key: String) -> Double {
        raw[key]?["resolved_duration_secs"] as? Double ?? 0
    }

    /// 缓存里有没有这个 key——给"正在搜索"占位行判断"引擎是不是已经写出结论了"用
    /// (`LyricsManagerView.refreshPlaceholder`):有就说明真实那一行已经存在于 `summaries`
    /// 里,占位行该让位了;没有就说明还在搜。只暴露"存不存在"这一个布尔,不直接开放 `raw`
    /// 本身——那份原始字典的字典级读写是这个类型自己的事,消费方不该绕过 Summary 这层接口。
    ///
    /// 只做精确字典查找会漏掉繁简写法不一致的情况:占位行的 key 是**当下这一刻**
    /// 播放器实时上报的 artist/title/album 拼出来的(EnrichCacheKeys.normalizedKey,
    /// 不含繁简折算)——引擎那条 enrichKey 同样不折算(必须跟 Apple Music/播放器
    /// 原始标签逐字节一致,见 enrich.go 那段注释),同一首歌只要播放器这次上报的专辑名
    /// 繁简写法跟当初解析那次不一样,拼出来的 key 就会对不上已经
    /// 写盘的那一条——即便磁盘里其实早就有真实的、
    /// 带着完整歌词的记录,这里也会永远判"没有",占位行"正在搜索…"就卡死不会让位(其它
    /// 视图能正常显示歌词,是因为它们走的是 EnrichCacheReader 的宽松匹配,那边已经在用
    /// EnrichCacheKeys.looseKey 折算繁简,只有这条独立维护的精确查找漏了这一层)。
    /// 精确命中优先,精确查不到再查宽松索引(`looseKeyIndex`)。
    public func hasEntry(forKey key: String) -> Bool {
        raw.contains(key) || self.key(matchingLoose: key) != nil
    }

    /// 列表里跟这个 key 宽松相等(大小写 / 空格 / 繁简不同)的第一条,没有就 nil。
    func key(matchingLoose key: String) -> String? {
        looseKeyIndex[EnrichCacheKeys.looseKey(key)]
    }

    /// key 正好是这个的那一条,没有就 nil。别换成 summaries.first(where:):上万条时每找一次都把条目逐个复制一遍,
    /// 歌词管理的 body 每算一次要找好几回。
    func summary(forKey key: String) -> Summary? {
        guard let index = summaryIndex[key], summaries.indices.contains(index) else { return nil }
        return summaries[index]
    }

    /// 懒解码某条的解析决策记录 —— 只在打开「解析决策」弹窗那一刻按 key 解一条,
    /// 见 Summary.hasDecision 的注释。
    func decodedDecision(for key: String) -> LyricsResolutionDecision? {
        Self.decodeDecision(Self.hydratedDecision(raw[key]?["lyrics_decision"], key: key))
    }

    /// 判决的候选明细(candidates / queries_tried)在旁路目录里(`DecisionSidecar`,引擎保存时拆出去),
    /// 按指纹补回来再解;指纹对不上就不补,弹窗那边显示「候选明细缺失」。老条目 / 还没被拆过的原样用。
    private static func hydratedDecision(_ value: Any?, key: String) -> Any? {
        guard let dict = value as? [String: Any] else { return value }
        let dir = LyrimusePaths.configFile(DecisionSidecar.directoryName)
        return DecisionSidecar.hydrate(dict, record: DecisionSidecar.loadRecord(key: key, directory: dir))
    }

    /// 「当前歌词的出处」那一槽(lyrics_decision_applied,引擎分槽写入)。
    /// 跟上面的 lyrics_decision(最近一次评估,可能维持原状、甚至输入是脏的)是两份记录:
    /// 一轮没采纳的评估会盖掉 lyrics_decision,但不动这一槽 ——「解析决策」弹窗靠它才能
    /// 永远解释"现在这份词是谁、凭什么选的"。老条目(分槽前写入)没有这一槽,弹窗侧有
    /// "最近评估恰好 applied 就当出处"的退路(见 LyricsDecisionSheet.init)。
    func decodedAppliedDecision(for key: String) -> LyricsResolutionDecision? {
        Self.decodeDecision(Self.hydratedDecision(raw[key].flatMap(DecisionSidecar.appliedSlot(of:)), key: key))
    }

    // 返回值含 yrc:「歌词管理」的单曲歌词时间轴偏移输入框需要跟 LocalPlaybackSource
    // 用同一份内容(lyrics+lyricsYRC)算出来的指纹去查/存 LyricsOffsetStore,不然算出来
    // 的 key 对不上真正播放时用的那个 key。
    ///
    /// `complete == false`:这一条的正文补不回来(正文小文件缺了 / 坏了,主缓存里也是精简的),返回的四份都是空的 ——
    /// 调用方别拿它去填编辑框再存回去,那会把盘上的歌词、译文、罗马音一起清掉。
    /// fallbackToMainCache:正文小文件读不回来时要不要解整份主缓存补(见 hydrate)。同一首歌别的写法(同曲条目、两份手改)传
    /// false:那几条不是用户在看的这一条,没有「补不回来就别再试」那道挡,主缓存每重写一次就在主线程上整份解一遍。
    public func detail(for key: String, fallbackToMainCache: Bool = true) -> (lyrics: String, tr: String, roma: String, yrc: String, complete: Bool) {
        let t0 = CFAbsoluteTimeGetCurrent()
        let complete = hydrate(key, fallbackToMainCache: fallbackToMainCache)
        let entry = raw[key] ?? [:]
        let result = (
            Self.nativeText(entry["lyrics"]),
            Self.nativeText(entry["lyrics_tr"]),
            Self.nativeText(entry["lyrics_roma"]),
            Self.nativeText(entry["lyrics_yrc"]),
            complete
        )
        // 基线埋点(见 LyricsManagerBaseline):记录直接从内存里拿这份数据要多久。
        LyricsManagerBaseline.logDetail(
            key: key,
            totalChars: result.0.count + result.1.count + result.2.count + result.3.count,
            elapsedMS: LyricsManagerBaseline.ms(since: t0))
        return result
    }

    /// 这一条译文的语言(`lyrics_tr_lang`,在索引里,不用补正文),不详时为空。
    public func translationLanguage(for key: String) -> String {
        raw[key]?["lyrics_tr_lang"] as? String ?? ""
    }

    /// 这一条借来的假名标注(`lyrics_kana`,在索引里,不用补正文),没有时为空。
    public func kanaDonor(for key: String) -> String {
        raw[key]?["lyrics_kana"] as? String ?? ""
    }

    /// 这一条用户手改的假名标注(`lyrics_kana_user`,在索引里),没有时为空。
    public func kanaUser(for key: String) -> String {
        raw[key]?["lyrics_kana_user"] as? String ?? ""
    }

    /// 这一条用户手改过的那几句罗马音的指纹(`lyrics_roma_user`,在索引里),没有时为空。
    public func romaUser(for key: String) -> String {
        raw[key]?["lyrics_roma_user"] as? String ?? ""
    }

    /// 这一条在哪些播放器里放时改用它自家平台那份(bundle id → 那份,`player_lyrics`,在索引里):只留换了正文、而且是对着
    /// 现在这份主歌词比出来的那几项,跟播放时 `PlayerLyricsVersion.chosen` 同一口径。
    func playerLyricsVersions(for key: String) -> [String: PlayerLyricsVersion] {
        guard let stored = raw[key]?["player_lyrics"] as? [String: [String: Any]],
              stored.values.contains(where: { !($0["lyrics"] as? String ?? "").isEmpty }) else { return [:] }
        _ = hydrate(key)
        let entry = raw[key] ?? [:]
        let lyrics = entry["lyrics"] as? String ?? ""
        let yrc = entry["lyrics_yrc"] as? String ?? ""
        var out: [String: PlayerLyricsVersion] = [:]
        for (bundleID, v) in stored {
            let version = PlayerLyricsVersion(
                mainFingerprint: v["main_fp"] as? String ?? "", source: v["source"] as? String ?? "",
                lyrics: v["lyrics"] as? String ?? "", lyricsYRC: v["yrc"] as? String ?? "",
                shiftMs: (v["shift_ms"] as? NSNumber)?.intValue ?? 0)
            if PlayerLyricsVersion.chosen([bundleID: version], bundleID: bundleID, lyrics: lyrics, lyricsYRC: yrc) != nil {
                out[bundleID] = version
            }
        }
        return out
    }

    /// 这一条的纯文本兜底(`plain_lyrics`,没有时间戳),没有时为空。正文要先补回来,同 `detail(for:)`。
    public func plainLyrics(for key: String) -> String {
        _ = hydrate(key)
        return Self.nativeText(raw[key]?["plain_lyrics"])
    }

    /// 这一条导出到歌词文件夹里的文件,`.lrc` 优先;磁盘上一个都没有为 nil。文件名有普通名和带哈希的消歧名两种
    /// (引擎导出时按有没有别的 key 折叠后同名来定),两种都试。
    public func lyricsFileURL(forKey key: String) -> URL? {
        let dir = Self.lyricsDir
        let bases = [EnrichCacheKeys.sanitizeFilename(key), EnrichCacheKeys.disambiguatedName(forKey: key)]
        for suffix in EnrichCacheKeys.lyricsFileSuffixes {
            for base in bases {
                let url = dir.appendingPathComponent(base + suffix)
                if FileManager.default.fileExists(atPath: url.path) { return url }
            }
        }
        return nil
    }

    // yrc 默认 nil = 不碰 lyrics_yrc 字段(只改整行歌词的保存)。传非 nil 的有三处:"联网搜索候选歌词"整条采纳某个
    // 候选(连同逐字一起换成这个候选的版本,有就设、没有就清空,不然旧逐字会继续绑在已经换掉的旧文本上);「歌词管理」
    // 的逐字编辑框和歌词窗口的外部编辑器,两处交的都是「只改字」套回去的那一份(11 章决策 52)。
    //
    // source 同理默认 nil:采纳候选时显式设成 candidate.source(见 LyricsManagerView 的
    // onApply),准确反映刚采纳的这份内容真实来自哪个平台;纯手改文本框(source 留 nil)
    // 则清空这个字段——手改之后已经不再是任何平台的原文,继续挂着旧的平台徽章比"无
    // 来源"更容易误导人,跟"人工修正"徽章(isManual)搭配显示才诚实。
    /// - markManual: 默认 true(手动编辑是人工修正)。采纳候选按「手动选定歌词后锁定」开关传:`manual_lyrics` 是
    ///   引擎侧所有自愈路径的一票否决闸(补空 / 重评 / 升级重试三条的第一行都看它),置真就等于把这首歌
    ///   冻结在这一份上。传 false 时**主动清掉**这个标记(连带导出的 .lrc 头里那行 `[manual:1]`,
    ///   否则引擎下次启动 importLyricsFromFiles 会拿文件头把它改回来)。
    /// - Parameter sourceChoice: 「用户选定了哪个源」。传非空字符串 = 记下这个选择;传空
    ///   字符串 = **显式清掉**(交回算法自由选源);传 nil = 不动这个字段。
    ///   语义见引擎侧 `enrichEntry.LyricsSourceChoice` 的注释:它跟 `markManual`
    ///   是两件事 —— 那个说"我改过正文,别碰",这个只说"我要这个源的词"。
    /// - Parameter fromManualPick: 这一笔是不是「采纳一条候选」(入口只有「搜索歌词…」
    ///   窗口,歌词管理也开它)。传 true 会写下内容指纹 `manual_pick_sha`,
    ///   供「手动选定歌词后锁定」开关**追溯**用;传 false(默认)会把它清掉。详见写入处的
    ///   注释与 `applyManualPickLock`。它跟 `markManual` 正交:markManual 决定"现在锁不锁",
    ///   这个只决定"以后开关打开时要不要把这首歌算进去"。
    /// - Parameters:
    ///   - bg: 采纳候选时这条候选的背景人声轨(`Candidate.lyricsBG`);nil = 不是采纳候选。
    ///   - trLang: 采纳候选时这条候选的译文语言(`Candidate.lyricsTrLang`);nil = 不动。
    ///   - trFrom: 采纳候选时这条候选的译文借自哪个源(`Candidate.lyricsTrFrom`);空 = 自带的。
    ///   - sourceURL: 采纳候选时这条候选在源网站上的页面(`Candidate.sourceURL`,只有 `LyricsSourceLink.pageHosts` 里的源有);空 = 没给,来源没变时引擎留着原来的。
    ///   - credit: 采纳候选时这条候选的出处(`Candidate.credit`),整份交回引擎;nil = 没给,来源没变时引擎留着原来的。
    ///   - onDevice: 采纳候选时这条候选的正文是不是读自本机(`Candidate.onDevice`);nil = 不是采纳候选,来源没变时引擎留着原来的记录。
    /// - Returns: 引擎有没有执行成功。「采纳候选」的面板等着它
    ///   决定挪不挪「当前使用」徽标、给成功还是失败的回声;失败原因照旧写在 `lastError`。
    ///   老调用点不关心结果,所以 `@discardableResult`。
    @discardableResult
    public func saveEdit(key: String, lyrics: String, tr: String, roma: String, yrc: String? = nil,
                         source: String? = nil, markManual: Bool = true,
                         sourceChoice: String? = nil, fromManualPick: Bool = false,
                         bg: String? = nil, trLang: String? = nil, trFrom: String = "", onDevice: Bool? = nil,
                         sourceURL: String = "", credit: LyricsCredit? = nil) async -> Bool {
        await saveEdit(key: key, lyrics: lyrics, tr: tr, roma: roma, yrc: yrc, source: source, markManual: markManual,
                       sourceChoice: sourceChoice, fromManualPick: fromManualPick, bg: bg, trLang: trLang, trFrom: trFrom,
                       onDevice: onDevice, sourceURL: sourceURL, credit: credit, undoable: false).ok
    }

    /// 同上,交回引擎的整份结果。`undoable` 为真时引擎留下这首改之前的完整状态,成功时 `undoID` 是撤这一笔用的 id
    /// (`undoEdit`;后台服务没在跑、走一次性子命令时没有)。
    func saveEdit(key: String, lyrics: String, tr: String, roma: String, yrc: String? = nil,
                  source: String? = nil, markManual: Bool = true,
                  sourceChoice: String? = nil, fromManualPick: Bool = false,
                  bg: String? = nil, trLang: String? = nil, trFrom: String = "", onDevice: Bool? = nil,
                  sourceURL: String = "", credit: LyricsCredit? = nil, kanaUser: String? = nil, undoable: Bool) async -> EnrichEditChannel.Result {
        // 字段规则(译文换了清译文记录、罗马音描述旧正文就清掉、采纳留内容指纹……)都在引擎的
        // applySaveEdit,这里只把参数原样交过去。nil 的参数不传 = 引擎那边不动这个字段。
        var fields: [String: Any] = [
            "key": key, "lyrics": lyrics, "tr": tr, "roma": roma,
            "mark_manual": markManual, "from_manual_pick": fromManualPick,
        ]
        if let yrc { fields["yrc"] = yrc }
        if let source, !source.isEmpty { fields["source"] = source }
        if let sourceChoice { fields["source_choice"] = sourceChoice }
        if let bg { fields["bg"] = bg }
        if let trLang { fields["tr_lang"] = trLang }
        if !trFrom.isEmpty { fields["tr_from"] = trFrom }
        if !sourceURL.isEmpty { fields["source_url"] = sourceURL }
        if let credit { fields["credit"] = credit.jsonObject }
        if let onDevice { fields["on_device"] = onDevice }
        if let kanaUser { fields["kana_user"] = kanaUser }
        if undoable { fields["undoable"] = true }
        return await commit("save_edit", fields)
    }

    /// 撤销带 undoable 的那一笔(`saveEdit` / `savePlainTextEdit` / `setInstrumental`,或者「重新自动匹配」结论里的 undo_id):
    /// 引擎核对这首之后没被动过,把条目、同组写法、留底、导入库记录原样放回、重新导出歌词文件(enrichundo.go)。
    /// 失败时 `errorCode` 说原因(`LyricsEditUndo.reasonKey`)。
    func undoEdit(undoID: String) async -> EnrichEditChannel.Result {
        await commit("undo_edit", ["undo_id": undoID])
    }

    /// 开关翻面前后要告诉用户的那几个数。
    ///
    /// 光有"改了几首"不够 —— 0 首有两种完全不同的成因(从没手动选过 / 选过但内容已被自动
    /// 换掉),界面得能分开说,否则就只剩一个静默的"什么都没发生"。见 ManualPickLock.PickState。
    public struct ManualPickLockStats: Sendable {
        /// 有留痕的总数(不论内容还在不在)。
        public var picked = 0
        /// 其中内容仍是当初选定那一份的。
        public var stillOriginal = 0
        /// 这次真会被改动的(内容还在 + 锁定状态跟目标相反)。按这边读得到的正文算,正文小文件读不回的那几条算不进来;
        /// 要准数问引擎(`manualPickLockCount`)。
        public var targets = 0
    }

    /// 锁定开关要逐条比主歌词:有选定指纹的那几条先从正文小文件补成完整条目(主歌词只在小文件里)。
    private func hydratePicked() {
        for key in raw.pickedKeys { hydrate(key, fallbackToMainCache: false) }
    }

    public func manualPickLockStats(locking: Bool) -> ManualPickLockStats {
        var stats = ManualPickLockStats()
        hydratePicked()
        for entry in raw.pickedEntries {
            let state = ManualPickLock.state(
                sha: entry["manual_pick_sha"] as? String,
                lyrics: entry["lyrics"] as? String ?? "")
            // 同一首歌的手改副本跟着原件翻,不算数(跟引擎 count_manual_lock 一样)。
            guard state != .neverPicked, (entry["lyrics_entity_origin"] as? String ?? "").isEmpty else { continue }
            stats.picked += 1
            guard state == .original else { continue }
            stats.stillOriginal += 1
            if ((entry["manual_lyrics"] as? Bool) ?? false) != locking { stats.targets += 1 }
        }
        return stats
    }

    /// 开关翻到 `locking` 时引擎会改几首,只数不改(引擎侧 count_manual_lock,跟 set_manual_lock 挑的是同一批)。
    /// 判据要逐条比主歌词,这边主歌词只在正文小文件里,小文件缺了、坏了就比不了,`manualPickLockStats` 会把那几条
    /// 算成「已被换掉」;引擎手上是完整的。问不到引擎(没响应、缓存没读进来)时 nil。
    public func manualPickLockCount(_ locking: Bool) async -> Int? {
        let result = await EnrichEditChannel.send("count_manual_lock", ["value": locking])
        return result.ok ? result.changed : nil
    }

    /// 把有选定指纹、内容还是当初那一份的几首的 `manual_lyrics` 批量翻成 `locking`。挑哪几首、连 .lrc 文件头一起重写,
    /// 都由引擎按 ManualPickLock.shouldFlip 同一判据做(见引擎侧 set_manual_lock)。
    /// - Returns: `ok` = 引擎那边真的写成了(失败原因在 `lastError`);`changed` = 改了几首。
    ///   调用方必须先看 `ok`:写失败时 `changed` 也是 0,只看它会把失败说成「已经都是锁定状态」。
    @discardableResult
    public func applyManualPickLock(_ locking: Bool) async -> (ok: Bool, changed: Int) {
        let result = await commit("set_manual_lock", ["value": locking])
        return (result.ok, result.changed)
    }

    /// 采纳一条"仅纯文本"候选(LyricsSearchService.Candidate.isPlainTextOnly,「搜索候选
    /// 歌词」弹窗里点"采用为静态文本"),刻意**不走** saveEdit:
    ///
    /// - 不写 lyrics/lyrics_tr/lyrics_roma/lyrics_yrc 这几个"带时间戳"专用字段,改写
    ///   独立的 plain_lyrics(引擎侧 enrichEntry.PlainLyrics 头注解释了为什么必须
    ///   分开存,不能塞进 lyrics 冒充一份)——桌面悬浮歌词/灵动岛这些依赖时间戳的展示面
    ///   因此会继续如实显示"无歌词",只有「歌词窗口」会认这个新字段、走静态展示。
    /// - 不置 manual_lyrics:跟 saveEdit 里"采纳候选不算手动编辑"是同一个理由,这样以后
    ///   如果这首歌哪个源出了带时间戳的版本,自动匹配仍然能接手升级,不会被这次的纯文本
    ///   兜底永久冻结。
    /// - 不导出 .lrc 文件:plain_lyrics 没有时间戳,不是 EnrichCacheKeys.lyricsFileSuffixes
    ///   那几种导出格式能装的东西。
    /// - Returns: 有没有真的落盘,同 `saveEdit`。
    @discardableResult
    public func savePlainTextEdit(key: String, plainLyrics: String, source: String) async -> Bool {
        await savePlainTextEdit(key: key, plainLyrics: plainLyrics, source: source, undoable: false).ok
    }

    /// 同上,交回引擎的整份结果;`credit`、`undoable` 同 `saveEdit`。
    func savePlainTextEdit(key: String, plainLyrics: String, source: String, credit: LyricsCredit? = nil,
                           undoable: Bool) async -> EnrichEditChannel.Result {
        var fields: [String: Any] = ["key": key, "plain_lyrics": plainLyrics, "plain_lyrics_source": source]
        if let credit { fields["credit"] = credit.jsonObject }
        if undoable { fields["undoable"] = true }
        return await commit("save_plain_text", fields)
    }

    /// 这条写法现在在哪个实体、哪个共享组,取自刚重读的快照(拆开之后比播放那一侧的读取早一拍);没有实体 id 时是 nil。
    func songMembership(forKey key: String) -> SongVersions.Membership? {
        guard let entry = raw[key], let song = entry["song"] as? String, !song.isEmpty else { return nil }
        return SongVersions.Membership(song: song, share: (entry["song_share"] as? Int) ?? 0)
    }

    /// 这条写法所在的那首歌一共有几种写法(含它自己);没有实体 id 时为 0。
    func songVersionCount(forKey key: String) -> Int {
        guard let song = songMembership(forKey: key)?.song else { return 0 }
        return songVersionCounts[song] ?? 0
    }

    /// 「同一首歌的其他写法」里的拆开:keys 这几条从所在实体里拆出去,引擎记下拆开记录、同步过去的歌词换回原来那份
    /// (18 章决策 28)。回报引擎有没有做成。
    @discardableResult
    func splitSong(keys: [String]) async -> Bool {
        await commit("split_song", ["keys": keys]).ok
    }

    /// 同一个共享组里内容不同的几份手改原件(见 SongVersions.manualConflict),歌词同步关着、没有实体 id、只有一份时是空的。
    /// 成员取播放那一侧的读取、再用这份快照校正;正文按需从小文件补(只补这首歌的几条),补不回来的那条不算。
    func manualConflict(forKey key: String) -> [String] {
        guard EnrichCacheReader.sharesEntityLyrics, let own = songMembership(forKey: key) else { return [] }
        var keys = Set(EnrichCacheReader.songShareMembers(of: own))
        keys.insert(key)
        var members: [SongVersions.ManualCandidate] = []
        // 手改只在同一个共享组里同步(18 章决策 58),两份手改也只在组里算冲突。
        for k in keys.sorted() where songMembership(forKey: k) == own {
            let d = detail(for: k, fallbackToMainCache: k == key)
            guard d.complete, let entry = raw[k] else { continue }
            members.append(SongVersions.ManualCandidate(
                key: k, manual: entry["manual_lyrics"] as? Bool ?? false,
                origin: entry["lyrics_entity_origin"] as? String ?? "",
                pickSHA: entry["manual_pick_sha"] as? String, lyrics: d.lyrics, yrc: d.yrc))
        }
        return SongVersions.manualConflict(members)
    }

    /// 「同一首歌的其他写法」里一条写法要显示的几样(18 章决策 38)。
    struct VersionFacts {
        /// 收录的播放器(bundle id);inferred:没记下来,从播放器给的 id 推断的。
        let players: [String]
        let playersInferred: Bool
        /// 播放器报的时长,没报时 nil。
        let durationSecs: Double?
        let score: Int?
        let lyrics: String
        let yrc: String
        /// 正文补全了(正文小文件读得回来)。补不回来时歌词按不知道算,不拿来比。
        let complete: Bool
    }

    /// 正文按需从小文件补(只补这首歌的几条),补不回来时不解整份主缓存;缓存里没有这条时 nil。
    func versionFacts(forKey key: String) -> VersionFacts? {
        guard raw.contains(key) else { return nil }
        let d = detail(for: key, fallbackToMainCache: false)
        guard let entry = raw[key] else { return nil }
        let p = SongVersions.players(entry: entry)
        return VersionFacts(players: p.bundleIDs, playersInferred: p.inferred,
                            durationSecs: (entry["duration_secs"] as? Double).flatMap { $0 > 0 ? $0 : nil },
                            score: entry["lyrics_score"] as? Int, lyrics: d.lyrics, yrc: d.yrc, complete: d.complete)
    }

    /// 两份手改选 key 这一份统一:别的原件换成它的副本(引擎先另存它们),其余写法跟上(18 章决策 31)。
    @discardableResult
    func resolveManualConflict(key: String) async -> Bool {
        await commit("resolve_manual_conflict", ["key": key]).ok
    }

    /// 恢复合并:删掉 keys 两两之间的拆开记录(两边各自所在实体的全部写法),引擎重建之后按证据重新合。
    @discardableResult
    func unsplitSong(keys: [String]) async -> Bool {
        await commit("unsplit_song", ["keys": keys]).ok
    }

    /// 用户手动标 / 撤「纯音乐」(详情页那对按钮、搜索候选歌词面板标题栏的按钮)。
    /// 只置一个字段、不碰 lyrics/manual_lyrics/source;撤销时把键整个删掉(引擎侧 omitempty,false 与缺失等价)。
    /// 标上之后各处按纯音乐显示、不显示条目里的歌词(EnrichCacheReader.makeLyrics),引擎也不再自动搜歌词;
    /// 撤掉之后歌词原样回来。回报有没有落盘。为什么标记压过歌词、哪些操作撤标,见 11 章决策 50。
    @discardableResult
    public func setInstrumental(key: String, _ value: Bool) async -> Bool {
        await setInstrumental(key: key, value, undoable: false).ok
    }

    /// 同上,交回引擎的整份结果;`undoable` 为真时引擎留下这首(连同跟着改的同组写法)改之前的样子,成功时 `undoID` 撤这一笔用。
    func setInstrumental(key: String, _ value: Bool, undoable: Bool) async -> EnrichEditChannel.Result {
        var fields: [String: Any] = ["key": key, "value": value]
        if undoable { fields["undoable"] = true }
        return await commit("set_instrumental", fields)
    }

    /// 「歌词正确」:让引擎记下用户认可了 `lyrics` 这一份(为假时去掉),正文和别的字段都不动。引擎那边的正文已经不是这一份时
    /// 不记,结果的 errorCode 是 `LyricsConfirmation.changedCode`。
    func setConfirmed(key: String, _ value: Bool, lyrics: String) async -> EnrichEditChannel.Result {
        await commit("confirm_lyrics", ["key": key, "value": value, "lyrics_sha": ManualPickLock.fingerprint(lyrics: lyrics)])
    }

    /// 「写入歌曲文件」写之前:引擎查这个文件能不能写、里面原本有没有歌词,不写东西(11 章决策 162)。
    func probeFileLyrics(path: String) async -> EnrichEditChannel.Result {
        await EnrichEditChannel.send("probe_file_lyrics", ["file_path": path])
    }

    /// 把这一首的歌词写进它的本地文件;`overwrite` 为假时文件里已有歌词就不写。不改缓存,不用重读。`player` 是放这个文件的
    /// 播放器,Apple Music 的曲目引擎只写歌词文字。
    func writeFileLyrics(key: String, path: String, player: String, overwrite: Bool) async -> EnrichEditChannel.Result {
        await EnrichEditChannel.send("write_file_lyrics",
                                     ["key": key, "file_path": path, "player": player, "value": overwrite])
    }

    /// 多选「全部标为纯音乐」:一次请求带上全部 key,引擎一次改完,App 也只重读一遍缓存。别逐首调上面那个:每首都要整份
    /// 重读一次缓存,选几百首要等好几分钟,列表跟着反复重建(见 11 章决策 92)。
    /// `undoable` 为真时这几首(连同跟着改的同组写法)只留一份记录、一个 `undoID`,撤销时有一首对不上就整笔拒绝(11 章决策 178)。
    func setInstrumental(keys: [String], _ value: Bool, undoable: Bool) async -> EnrichEditChannel.Result {
        guard !keys.isEmpty else { return EnrichEditChannel.Result(ok: true, changed: 0) }
        var fields: [String: Any] = ["keys": keys, "value": value]
        if undoable { fields["undoable"] = true }
        return await commit("set_instrumental", fields)
    }

    /// 一条记录会不会被引擎的补空扫描真的拿去搜:没词、没确证纯音乐、没人工
    /// 修正(有纯文本兜底的也算——那仍不是带时间轴的词),跟引擎侧 lyricsFillSweepCandidates
    /// 的三道硬闸同一口径;占位行不算(它此刻正在被搜)。「歌词管理」侧栏「⋯」/多选面板和设置页
    /// 「歌词库」面板三处按钮上的数字都从这里来,按钮上的数就是真会被搜的条数。
    nonisolated static func isFillSweepRetryable(_ s: Summary) -> Bool {
        !s.hasLyrics && !s.isInstrumental && !s.isManual && !s.isSearching
    }

    /// 「歌词管理」里删除(单条 / 多选批量)。删缓存条目的同时,引擎把这几首导出过的歌词文件挪进废纸篓、
    /// 删掉判决旁路文件 —— "删除"在两边都是真删除,不留一份用户自己都不知道还在的归档。
    public func delete(key: String) async {
        await delete(keys: [key])
    }

    /// `snapshot`:确认框已经答应会先备份。没答应的照样当场再查一次卷。
    public func delete(keys: Set<String>, snapshot promised: Bool = false) async {
        // 只删真的还在缓存里的 key —— 选中集合里可能残留已失效的 key(筛选变了 / 点过刷新 / 别处删过),
        // 混进来不会删错东西(引擎那边也只删在的),但会让"删了 N 条"和要不要打快照的判断虚高。
        let victims = isReleased
            ? keys.sorted()
            : EnrichCacheKeys.deletionPlan(selected: keys, existing: Set(raw.keys))
        guard !victims.isEmpty else { return }
        // 阈值以上才先打快照:打一份要读几千个小文件、压缩十几 MB,删一条付不起;删一条也够不上"手滑毁一片",
        // 它的兜底是引擎把文件挪进废纸篓。歌词目录跟废纸篓不在一个卷上时这个兜底没有(引擎挪不过去就直接删),删一条也打。
        let lyricsDir = Self.lyricsDir
        var snapshot = promised || victims.count >= Self.autoSnapshotDeleteThreshold
        if !snapshot { snapshot = await Task.detached(priority: .userInitiated) { Self.missesTrash(lyricsDir: lyricsDir) }.value }
        if snapshot {
            guard await takeAutoSnapshot(reason: "delete") else { return }
        } else {
            lastAutoSnapshotURL = nil // 这次没打快照,下面那行日志别写成上一次的
        }
        let result = await commit("delete", ["keys": victims])
        guard result.ok else { return }
        // 条目删了,「已校准」名单里对应那几条也跟着走:留着的话,这首歌下次重新解析出来的新歌词会一上来就
        // 不许后台升级,而它的校正值早就跟着旧内容作废了(校正值 key 里含内容指纹,见 LyricsPinStore)。
        // 放在删成功之后:失败时条目还在,pin 也不该丢。
        LyricsPinStore.shared.remove(keys: Set(victims))
        // 删除不可逆(单条走废纸篓,批量靠自动快照):用户事后问"我的歌词怎么少了"时,这一行是唯一能回答
        // "什么时候删的、删了几条、有没有快照"的东西。
        logger.notice("""
            delete: removed \(result.changed, privacy: .public) entries, \
            snapshot=\(self.lastAutoSnapshotURL?.lastPathComponent ?? "none", privacy: .public)
            """)
    }

    /// 「缓存占用查看 + 一键清空」里的清空 —— 真删除:缓存全清,歌词目录里认得出的歌词文件全部挪进废纸篓
    /// (只认四个歌词后缀,这个目录是用户可以自己指定的,可能还放着别的东西)。包括手动编辑 / 采纳过的内容,
    /// 这份缓存没有"哪些是临时的"之分。破坏性要在 UI 侧用强提示说清楚,这里只负责执行。
    /// 清掉了返回 true;备份没成、引擎没执行时返回 false(红字横幅已经在说),调用方别当作已清空。
    @discardableResult
    public func clearAll() async -> Bool {
        // 快照必须排在最前面:buildArchive 读的是磁盘上的 lyrics/ 文件族,清完就什么都读不到了。
        // 这一层是「清空全部」唯一的可恢复层(见 11 章「设计决策与已知坑」里「清空全部」那条)。
        guard await takeAutoSnapshot(reason: "clear") else { return false }
        logger.notice("""
            clearAll: wiping \(self.raw.count, privacy: .public) entries, \
            snapshot=\(self.lastAutoSnapshotURL?.lastPathComponent ?? "none", privacy: .public)
            """)
        let result = await commit("clear_all")
        guard result.ok else { return false }
        // 「已校准」名单跟着一起清:名单里那些 key 对应的条目都不在了,留着就是一份孤儿名单,引擎会继续
        // 一票否决这些歌的自动重选。(这跟「清空全部时间轴校正」是两个入口:那个清校正值,这个清内容。)
        LyricsPinStore.shared.removeAll()
        return true
    }

    enum BatchImportPhase {
        case backingUp, writing
    }

    /// 「导入歌词文件夹」:先打自动快照(一次改写很多首),再交给引擎按预览表写入(import_lyrics_batch,见
    /// LyricsBatchImport)。返回写了几首;nil = 备份没成或引擎没执行。
    func importLyricsBatch(staging: URL, mode: String, items: [[String: Any]],
                           onPhase: (BatchImportPhase) -> Void = { _ in }) async -> Int? {
        onPhase(.backingUp)
        guard await takeAutoSnapshot(reason: "import", abortMessage: L10n.t("自动备份失败，为避免数据无法恢复，本次未执行导入。请检查磁盘空间和配置文件夹的写入权限后重试"))
        else { return nil }
        onPhase(.writing)
        let result = await commit("import_lyrics_batch", ["staging": staging.path, "mode": mode, "items": items])
        return result.ok ? result.changed : nil
    }

    /// 监视文件夹的自动导入(LyricsImportWatcher):按 `library` 方式交引擎,只补没有歌词的条目、其余进导入库,不打快照。
    /// 返回写了几首加存了几份;nil = 引擎没执行。
    /// `watchFolder`:监视的文件夹,引擎据此给存进导入库的记录记下来源文件。
    func importLyricsLibrary(staging: URL, items: [[String: Any]], watchFolder: String) async -> Int? {
        let result = await commit("import_lyrics_batch", ["staging": staging.path, "mode": "library", "items": items,
                                                          "watch_folder": watchFolder])
        return result.ok ? result.changed : nil
    }

    /// 监视文件夹里删掉、挪走了这几个文件(绝对路径):从它们存进导入库的记录作废。返回作废了几份;nil = 引擎没执行。
    func dropImportedFromWatchFiles(_ paths: [String]) async -> Int? {
        let result = await commit("drop_imported_lyrics", ["watch_files": paths])
        return result.ok ? result.changed : nil
    }

    /// 「导入库」面板里删掉几份(记录文件名),`all` 为真时整个清空。已用在歌曲上的歌词不变。
    func dropImportedLyrics(files: [String], all: Bool) async -> Bool {
        await commit("drop_imported_lyrics", ["import_names": files, "value": all]).ok
    }

    /// 批量删除到几条起,值得先打一份自动快照。见 delete(keys:) 里那段注释。
    static let autoSnapshotDeleteThreshold = 5

    /// 破坏性操作前打自动快照。返回 false = 有歌词文件却没备份成(打包失败、盘满),调用方就此停手:
    /// 确认框承诺了「会先自动备份」,备份没成还照删,出了事就没有可恢复层。歌词文件夹里本来就没有
    /// 可打包的文件时不算失败(没有东西可丢)。
    private func takeAutoSnapshot(reason: String, abortMessage: String? = nil) async -> Bool {
        lastAutoSnapshotURL = await LyricsBackupStore.writeAutoSnapshot(reason: reason)
        guard lastAutoSnapshotURL == nil, !LyricsBackupStore.hasNoLyricsFiles() else { return true }
        editError = abortMessage ?? L10n.t("自动备份失败，为避免数据无法恢复，本次未执行删除。请检查磁盘空间和配置文件夹的写入权限后重试")
        logger.error("autoSnapshot(\(reason, privacy: .public)) failed, destructive edit aborted")
        return false
    }

    /// 从一份自动快照把歌词库铺回去:`LyricsBackupStore.restoreAutoSnapshot` 铺文件、留待采纳的非歌词字段,
    /// 再由它交给引擎收进缓存(adopt_restore),最后刷新列表。返回给用户看的一句结果;nil = 读不出这份快照。
    func restoreFromAutoSnapshot(_ snapshot: LyricsBackupStore.Snapshot) async -> String? {
        guard let result = await LyricsBackupStore.restoreAutoSnapshot(snapshot) else { return nil }
        // 读不出来时也要重读:引擎收进这份备份时会把记录文件重新写一份。
        if !isReleased || unreadable != nil { await reloadAfterEdit() }
        refreshSizeBytes()
        var lines = [String(format: L10n.plural("已恢复 %d 个歌词文件（新增 %d、覆盖 %d）", count: result.total),
                            result.total, result.added, result.overwritten)]
        if result.failed > 0 {
            lines.append(String(format: L10n.t("另有 %d 个文件未能写入歌词文件夹，请检查写入权限和磁盘空间"), result.failed))
        }
        if !result.adopted {
            lines.append(L10n.t("歌词引擎本次未能将它们收入缓存，列表中暂时不可见；文件已在歌词文件夹中，歌词引擎下次启动时将自动导入"))
        }
        return lines.joined(separator: "\n")
    }

    /// 把一次改动交给引擎(见 EnrichEditChannel),完了按引擎写好的盘上内容刷新列表,并让正在放的
    /// 那首重读歌词。快照没人在看(isReleased)时不读盘:改动已在引擎那边落定,下次打开时再读。
    @discardableResult
    private func commit(_ op: String, _ fields: [String: Any] = [:]) async -> EnrichEditChannel.Result {
        editsInFlight += 1
        defer {
            editsInFlight -= 1
            scheduleReleaseIfUnheld()
        }
        let result = await EnrichEditChannel.send(op, fields)
        if !isReleased { await reloadAfterEdit() }
        if result.ok {
            if editError != nil { editError = nil }
        } else if LyricsEditUndo.isRefusal(code: result.errorCode) || result.errorCode == LyricsConfirmation.changedCode {
            // 撤销被引擎按规矩拒了(过了时限、这首又被改过):什么都没写,原因由撤销按钮的回声说,不挂写盘失败(见 11 章决策 181)。「歌词正确」时那份词已经被换掉也一样。
        } else if let error = result.error, result.errorIsLocalized {
            editError = String(format: L10n.t("写入本地记录文件失败：%@"), error)
        } else {
            // 引擎回的是英文的内部错误(「save_edit: empty key」这类),原样拼进界面没有意义;原文进日志。
            editError = L10n.t("写入本地记录文件失败，歌词引擎未能执行此次修改")
            logger.error("enrich edit \(op, privacy: .public) failed: \(result.error ?? "", privacy: .public)")
        }
        PlaybackCoordinator.shared.refreshLyricsForCurrentTrack()
        // 上面读过盘的话 performReload 已经算过一次占用了。
        if isReleased { refreshSizeBytes() }
        return result
    }

    // 删完之后把侧栏「⋯」里那个"缓存占用"数字刷新一遍:它恰好就是"清空全部缓存"这个破坏性入口的标签,
    // 批量删掉几百条之后还挂着删之前的值,显示一个明显偏大的陈旧值容易让人误判。
    //
    // 只重算大小,不走 reload():没人在看快照时 commit 不 reload,而这个数字仍要跟着变;reload() 还会顺手把
    // lastError 清掉,吞掉刚刚可能产生的错误提示。
    private func refreshSizeBytes() {
        let cacheURL = Self.cacheURL
        let lyricsDir = Self.lyricsDir
        Task { [weak self] in
            let bytes = await Task.detached(priority: .utility) {
                Self.directorySizeBytes(lyricsDir) + Self.fileSizeBytes(cacheURL)
            }.value
            if self?.totalSizeBytes != bytes { self?.totalSizeBytes = bytes }
        }
    }

}

// 引擎固化的解析决策记录 —— 跟 lyrimuse-engine/decision.go 的 lyricsDecision 逐字段对应
// (snake_case 由 JSONDecoder 的 convertFromSnakeCase 兜),只读展示,永远不写回。
// 得分明细直接复用 LyricsSearchService.ScoreTerm:引擎两条路径吐的是同一套
// scoreTerm(kind/points),这边的本地化文案(label/detail)天然通用。
struct LyricsResolutionDecision: Decodable {
    let path: String
    let decidedAt: Int?
    let scoringVersion: Int?
    /// 同一主版本下的开发修订号(引擎 lyricsScoringRevision),跟 scoringVersion 一起比新旧;nil = 0。
    let scoringRevision: Int?
    let queryArtist: String?
    let queryTitle: String?
    let queryAlbum: String?
    let durationSecs: Double?
    let sourcesResponded: [String]?
    /// 这一轮因源级熔断被跳过、压根没问的源(引擎 `sources_skipped`)。面板上单列「已跳过」,不算进「未应答」。
    let sourcesSkipped: [String]?
    /// 问了、没给候选的源:正常答完的 / 没问成的。两样都没有 = 老判决,分不清(见 `DecisionSourceReplies`)。
    let sourcesEmpty: [String]?
    let sourcesUnanswered: [String]?
    let winner: String?
    let applied: Bool?
    let candidates: [Candidate]?
    /// 这一轮走到过哪条**标题反查**(引擎的 retry_method:`title-from-album` /
    /// `title-from-artist-search`),以及反查出来的曲名。两个字段成对出现,
    /// **很少有存档带它们(千分之几)** —— 罕见,但发生时它是关于这次解析最重要的
    /// 一个事实:这份词是用**另一个曲名**找回来的,本地那个曲名压根搜不到。
    /// 所以它在面板上是一条**条件横幅**,不是查询词摘要里一个平淡的组头
    /// (跟「只有首轮一组时不显示查询词摘要」是同一个规矩:罕见 + 决定性 = 条件显示)。
    let retryMethod: String?
    let correctedTitle: String?
    /// 候选明细挪到了旁路文件、却按指纹补不回来(`DecisionSidecar`)。true 时候选表显示「明细缺失」,
    /// 而不是误报成「本轮没有源返回候选」。
    let detailsExternal: Bool?
    /// 这一轮**实际问出去的每一组查询词**(引擎侧见 querylog.go)。
    /// 上面 queryArtist/queryTitle/queryAlbum 记的只是**首轮**那一组;一轮解析最多会换五种
    /// 问法(拆分重入 / 别名轮 / 首歌手变体轮 / 两种标题反查)。**老存档里没有这个字段**,
    /// 恒为 nil —— 跟 coverUrl 同一个道理,存档是当时那一刻的固化,不能事后补。
    let queriesTried: [TriedQuery]?

    /// 一组真正发出去的查询词。字段名对着引擎的 lyricQueryRecord;这个类型走
    /// `.convertFromSnakeCase`,而这几个键都是单词、没有下划线,所以不用手写 CodingKeys。
    struct TriedQuery: Decodable, Identifiable {
        var id: String { "\(reason ?? "")|\(origin ?? "")|\(artist)|\(title ?? "")|\((sources ?? []).joined(separator: ","))" }
        let artist: String
        let title: String?
        /// 这一组是哪一轮问的。空 / nil = 首轮。取值全集见引擎的 lyricQueryReason*,
        /// 中文译名在 LyricsDecisionSheet.queryReasonLabel(漏补就会在界面上印英文串)。
        let reason: String?
        /// 换名重查时这个名字从哪来。空 / nil = 不是换名重查。取值全集见引擎的 lyricQueryOrigin*,
        /// 译名在 LyricsDecisionSheet.queryOriginLabel。
        let origin: String?
        /// 这一轮**只**问了这几个源(别名轮的定向重查)。空 = 没有限制。
        let sources: [String]?
    }

    struct Candidate: Decodable, Identifiable {
        var id: String { source }
        let source: String
        let score: Int
        let scoreTerms: [LyricsSearchService.ScoreTerm]?
        let title: String?
        let artist: String?
        let album: String?
        /// 这个源当时给出的封面。**老存档里没有这个字段**,所以恒为 nil ——
        /// 存档是"当时那一刻的固化",不能事后补(现在再查一次拿到的不是当时那个)。
        ///
        /// **必须叫 `coverUrl`,不能写成 `coverURL`**。这个类型走的是
        /// `.convertFromSnakeCase`(见上面 decoder 的配置),它把 `cover_url` 转成的是
        /// `coverUrl`(小写 rl),跟 `coverURL` 不相等 —— 写成 `coverURL` 时
        /// `decodeIfPresent` 直接给 nil,**一个封面都不会显示,而其它字段全正常**,是那种
        /// 光看代码完全看不出来的静默失效。
        ///
        /// 隔壁 `LyricsSearchService.RawCandidate` 用的是同一份 JSON 里的同一个字段,但它
        /// 写成 `coverURL` 没问题 —— 因为那边**手写了完整的 CodingKeys**(`case coverURL =
        /// "cover_url"`)、根本没开 convertFromSnakeCase。两处看着矛盾,其实是两套解码策略,
        /// 别照着那边"统一"过来。
        let coverUrl: String?
        let sourceReportedDurationSecs: Double?

        /// 显示用的封面地址。自定义歌词来源交的记进 `PluginCoverOrigins`,显示时请引擎代取。
        var displayCoverURL: String? {
            PluginCoverOrigins.shared.note(coverUrl, source: source)
            return coverUrl
        }
        let hasWordTiming: Bool?
        let instrumental: Bool?
        /// 曲库里有这首、平台上没有歌词文本的 -1 分伪候选(引擎 `track_found_no_lyrics`)。**老存档里没有这个字段**。
        let trackFoundNoLyrics: Bool?
        /// 这条纯音乐标记是正在放的播放器自己给的(引擎的 `player_instrumental`):有它时其余候选都没采用。
        /// **老存档里没有这个字段**,恒为 nil。
        let playerInstrumental: Bool?
        /// 这条候选的正文跟**哪些**其它源高度一致。
        /// 打分那一行 `consensus +250/+150` 只说了"有几家印证",答不出"跟谁"——而
        /// "冠亚军这两份到底是不是同一份词"正是复盘微弱分差时唯一要问的问题。
        /// **老存档里没有这个字段**,恒为 nil。
        let consensusPeers: [String]?
    }
}
