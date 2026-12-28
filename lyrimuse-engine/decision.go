package main

import (
	"context"
	"fmt"
	"log/slog"
	"sort"
	"strings"
	"time"
)

// 歌词解析的**决策记录**(加,吸收自对比审阅 C2/C3)。
//
// 背景:歌词缓存"解析一次永久保留",而选中哪个源有相当大的运气成分(20 秒总上限内哪些源
// 赶上了这一轮,见 enrichEntry.LyricsScore 的注释)。此前缓存里只存胜者的总分,事后想知道
// "为什么是这个源"只能靠「歌词管理」重新联网搜一遍 —— 而重搜是**另一轮抽签**,合法地
// 给出另一组候选(比如决策时手里有时长、重搜时没有)。当时的修补是把 duration_secs 存下来,堵了一个
// 输入差异;这里把**决策本身**存下来,堵掉整类问题:哪些源应答了、各自得了多少分、
// 为什么被拒,几个月后离线也能一字不差地复盘。
//
// 三条铁律:
//  1. **只存元数据,绝不存歌词正文** —— 每条候选 ~200-400 字节,全缓存也就 ~0.3MB;
//     带上正文就是把缓存文件翻倍。
//  2. **只写不读** —— 解析逻辑的任何分支都不许读这个字段拿它当输入,否则"记录行为"
//     变成"影响行为",复盘价值就没了(对比审阅 C2:用 result-unchanged 断言守同一条线)。
//  3. 手动改过的条目(ManualLyrics)不更新 —— 三个写入站点本来就对 ManualLyrics 早退,
//     人工覆盖之前那份自动决策的记录就地保留,说明"自动选出来的曾经是什么"。
//
// 缓存里存**两槽**(分槽,三条铁律对两槽同样生效):
//   - lyrics_decision:最近一次评估 —— 可能维持原状,甚至输入本身是脏的(换曲窗口的
//     串扰时长,见 observeWrongDuration);
//   - lyrics_decision_applied:当前歌词的出处 —— 最近一次"胜者内容成为(或确认仍是)
//     当前歌词"的评估。
//
// 分槽的直接起因:一轮脏输入的 upgrade 评估把 first-resolve 的存档盖掉,「解析决策」
// 弹窗展示的记录跟生效歌词对不上号,用户拿它跟手动重搜一比更懵。字段注释见
// enrichEntry.LyricsDecisionApplied。
type lyricsDecision struct {
	// Path:这份记录来自哪条决策路径 —— "first-resolve"(首次解析)/"upgrade"(升级重试)/
	// "rescore"(打分规则换版后重选)。
	Path      string `json:"path"`
	DecidedAt int64  `json:"decided_at"`
	// 当时用的打分规则版本(lyricsScoringVersion)与开发修订号(lyricsScoringRevision)。跨版本对比 score
	// 没有意义,先看它。
	ScoringVersion  int `json:"scoring_version"`
	ScoringRevision int `json:"scoring_revision,omitempty"`
	// entryKey:这一轮评估的是哪条条目(缓存 key),不落盘。认在不在播只看它(lyricsDecisionIsPlaying)。
	entryKey string
	// 这一轮的查询词和校验用的曲长 —— 决策的完整输入。首次解析、resync-lyrics 记的是 searchQueryFields 改写过的,别的路径记播放器
	// 报的(歌名剥过括号);都不能拿来跟缓存 key 比。
	QueryArtist  string  `json:"query_artist,omitempty"`
	QueryTitle   string  `json:"query_title,omitempty"`
	QueryAlbum   string  `json:"query_album,omitempty"`
	DurationSecs float64 `json:"duration_secs,omitempty"`
	// 这一轮**应答过**的源(哪怕给的候选被判负分也算)。跟 LyricsSourcesSeen(只算给出
	// 可用候选的)的区别正是排查的第一问:酷狗是超时没露面,还是回了份烂候选?
	// 两回事,两种修法(对比审阅 C3:trace 把 no response / found-but-REJECT 分开报,同一个理由)。
	SourcesResponded []string `json:"sources_responded,omitempty"`
	// SourcesReached:这一轮有没有哪个歌词源正常应答过(口径同 lyricSourceRound.reached,查过没有这首也算应答)。false = 一个都没
	// 连上(断网、全被熔断),nil = 不知道(老记录、不是从一轮现查里来的)。用指针而不是 bool:false 要落盘,跟「不知道」分开。
	// 首次解析和补空在 buildLyricsDecision 之后填;重评只对有词的条目跑,不填。App 的遥测按它拆「没找到歌词」的原因(EnrichSourcePresence.missReason)。
	SourcesReached *bool `json:"sources_reached,omitempty"`
	// SourcesEmpty / SourcesUnanswered:这一轮问了、没给候选的源,按问没问成分开(lyricSourceRound.replies)。Empty 是正常答完、没有
	// 能给的;Unanswered 是没问成(超时、连不上、5xx、限流、被拒)。给了候选的在 SourcesResponded,没去问的在 SourcesSkipped。
	// 两样都没有 = 不知道(老记录)。跟候选明细一起存旁路文件(decisionstore.go),不占主缓存。
	SourcesEmpty      []string `json:"sources_empty,omitempty"`
	SourcesUnanswered []string `json:"sources_unanswered,omitempty"`
	// 这一轮因源级熔断被**跳过**(压根没发请求)的源,见 sourcebreaker.go——跟"超时没露面"
	// 又是另一回事:这是我们主动不问它。由三处写缓存点在 buildLyricsDecision 之后填。
	SourcesSkipped []string `json:"sources_skipped,omitempty"`
	// statsSkips:给各源近况统计的本轮没问到名单(lyricSourceRound.statsSkips),不落盘。nil = 这份决策不是从一轮
	// 现查里来的,统计退回按 SourcesSkipped 算。
	statsSkips map[string]string
	// statsAsked:这一轮真的问了的联网源(lyricSourceRound.askedSources),给各源近况统计算分母,不落盘。nil = 不是从一轮现查里来的,
	// 统计退回按「设置里开着」算。
	statsAsked []string
	// skipStats:被取消(用户点停止搜索、引擎退出)的那一轮,没问完,不进各源近况统计。不落盘。
	skipStats bool
	// 胜者的源名;空 = 这一轮没选出任何可用候选。
	Winner string `json:"winner,omitempty"`
	// 这次评估的结果有没有真的落到 Lyrics 字段上。upgrade/rescore 评估完维持现状时是
	// false —— 此时这份记录的含义是"最近一次完整评估的证据",不是"当前歌词的出处"。
	Applied bool `json:"applied"`
	// 全部候选(含被判负分的),按 scoredLyricCandidates 的排序原样保留。
	Candidates []lyricsDecisionCandidate `json:"candidates,omitempty"`
	// RetryMethod/CorrectedTitle:**胜者**是不是"标题反查改写标题之后"那一轮搜出来的,
	// 以及改写成了什么。两者都空 = 胜者来自按本地标题的正常那一轮(绝大多数情况)。
	//
	// 起因是一次事后无法审计的错配(打上花火被反查成《春雷》):存档里
	// 只有 winner/candidates 时,想知道"库里还有多少条是走这条高风险路径来的"完全无从
	// 下手——光看标题分不出对错,Uchiagehanabi→春雷(错)和 Black Hole→黑洞里(对)在
	// 标题层面是同一个形状。这两个字段把"走没走那条路径"变成可 grep 的事实。
	//
	// 仍然服从头注那条"只写不读"铁律:解析逻辑不许拿它当输入。
	RetryMethod    string `json:"retry_method,omitempty"`
	CorrectedTitle string `json:"corrected_title,omitempty"`
	// QueriesTried:这一轮**实际问出去的每一组查询词**,以及那一组只问了哪几个源
	// (机制与实测依据见 querylog.go 头注)。
	//
	// 上面 QueryArtist/QueryTitle/QueryAlbum 记的只是**首轮**那一组;而一轮解析最多会换
	// 五种问法(拆分重入 / 别名轮 / 首歌手变体轮 / 两种标题反查)。RetryMethod 只在胜者恰好
	// 来自反查轮时才有值 —— 实测全库 4390 条存档里它非空的只有 9 条(0.2%),所以"我到底
	// 拿哪些词问的"此前基本无从查起,而 09 章五条真实的"搜不到 / 配错了"根因全是问错了词。
	//
	// 同样服从头注那条"只写不读"铁律:解析逻辑不许拿它当输入。由三处写缓存点 +
	// 手动搜索 CLI 在 buildLyricsDecision **之后**填(跟 SourcesSkipped 同一个位置、
	// 同一个理由:不给这个函数再加参数)。
	QueriesTried []lyricQueryRecord `json:"queries_tried,omitempty"`
	// BorrowsOff:这一轮里因来源在设置里关着而没做的借用,「源名:名目」(名目见 sourceborrow.go 的 sourceBorrow*),按字典序。
	// 借的是来源的检索接口去认这是哪首歌、哪位歌手(标题反查、歌手名建议、按 ISRC 认录音),不是找歌词。关着的来源不进
	// SourcesSkipped:那是冷却缺席的名单,记进去会招来补搜。
	//
	// 同样服从头注那条"只写不读"铁律:解析逻辑不许拿它当输入。
	BorrowsOff []string `json:"borrows_off,omitempty"`
	// ReusedFrom:这份歌词不是这条自己检索来的,是从另一条复用过来的,值是那条的完整 key。非空时 Path 是
	// "cross-album-reuse"(另一张专辑下的同一段录音)或 "artist-alias-reuse"(KKBOX 的另一种歌手写法)。
	//
	// 需要它是因为复用之后这条的 Winner/Candidates 说的是别人那一轮的事:光看
	// lyrics_source=kugou 会以为这条自己问过酷狗,而它可能一次都没问成功过。排查"这首歌
	// 的词哪来的"时,这个字段是唯一能把两条记录接起来的线。
	//
	// 同样服从头注那条"只写不读"铁律:解析逻辑不许拿它当输入。
	ReusedFrom string `json:"reused_from,omitempty"`
	// WinnerArtist:胜者那条候选(候选里第一条 Source == Winner 的)所报的歌手名。候选明细挪到旁路
	// 文件之后(见 decisionstore.go),albumhint / learnedartistalias 要的就只是这一个字段,不必为它
	// 去读旁路文件。老记录没有它时由拆分那一步从候选里补上(decisionWinnerArtist)。
	WinnerArtist string `json:"winner_artist,omitempty"`
	// SongDurationSecs:decisionSongDurationSecs 的结论,同 WinnerArtist 在拆出候选明细时留下 —— albumhint 给 MV
	// 配专辑要的只是这一个数,拆完之后内存里已经没有候选了。
	SongDurationSecs float64 `json:"song_duration_secs,omitempty"`
	// DetailsExternal:这一槽的 candidates / queries_tried 已经挪到旁路文件(decisionstore.go)。读的一方
	// 按指纹补不回来时据此显示「候选明细缺失」,而不是误报成「本轮没有源返回候选」—— 候选为空时
	// Candidates 本来就因 omitempty 不落盘,光看字段在不在分不清这两种情况。
	DetailsExternal bool `json:"details_external,omitempty"`
}

// 一条候选的元数据 —— 字段跟 scoredLyricCandidateResult 一一对应,唯独**没有歌词正文**。
type lyricsDecisionCandidate struct {
	Source string `json:"source"`
	Score  int    `json:"score"`
	// 分数构成明细(或被判负分时的那条 reject 原因),kind 词汇表见 match.go 的 scoreTerm。
	ScoreTerms []scoreTerm `json:"score_terms,omitempty"`
	// 这个源实际匹配到的是哪首歌/哪个版本 —— 复盘"选错版本"类问题的关键字段。
	Title  string `json:"title,omitempty"`
	Artist string `json:"artist,omitempty"`
	Album  string `json:"album,omitempty"`
	// CoverURL:这个源当时给出的封面(加,决策面板把封面也显示出来)。
	// 跟 Title/Artist/Album 同一个用途 —— 判断"这个源匹配到的是不是同一个版本",而封面
	// 往往比专辑名更一眼看得出来(现场版/精选集/单曲封面差别很直观)。
	//
	// 实测(search-lyrics 真查一次《Shall We Dance (Live)》):网易云/酷狗/QQ/
	// LRCLIB **四个源都给得出**封面(LRCLIB 那条是 iTunes 的 mzstatic 图),连被判 -1 的
	// 候选也有。不过仍然当"可能为空"处理 —— 某个源某次没查到是正常的。
	// 存档里的 URL 还可能随时间失效 —— App 侧按"取不到就当没有"处理。
	//
	// 存量存档里没有这个字段,老的决策记录一律显示不出封面,这是预期行为(存档是
	// "当时那一刻的固化",不能事后补 —— 现在再去查一次封面,拿到的不是当时那个)。
	CoverURL                   string  `json:"cover_url,omitempty"`
	SourceReportedDurationSecs float64 `json:"source_reported_duration_secs,omitempty"`
	HasWordTiming              bool    `json:"has_word_timing,omitempty"`
	Instrumental               bool    `json:"instrumental,omitempty"`
	// TrackFoundNoLyrics:见 scoredLyricCandidateResult 同名字段(曲库里有这首、平台上没有歌词文本的 -1 分伪候选)。
	// 解析决策面板据此把它跟纯音乐标记一样放进不参赛的那一组,别当成一条 -1 分的正式候选去比分。
	TrackFoundNoLyrics bool `json:"track_found_no_lyrics,omitempty"`
	// PlayerInstrumental:见 scoredLyricCandidateResult 同名字段。解析决策面板拿它说明「其余候选为什么都没采用」。
	PlayerInstrumental bool `json:"player_instrumental,omitempty"`
	// BakedTranslationLines:见 scoredLyricCandidateResult 同名字段。
	BakedTranslationLines int `json:"baked_translation_lines,omitempty"`
	// ConsensusPeers:这条候选的正文跟**哪些**其它源高度一致。
	// 存档里原来只有 score_terms 里那一行 consensus +250/+150 的**分数**,答不出"跟谁"——
	// 而"冠亚军是不是同一份词"正是复盘微弱分差时唯一要问的问题(全库 4110 场竞争,分差
	// 中位 23 分、55.9% 是"分差<=40 且双方都有共识分")。名单由 contentConsensusPeers
	// 算好、经 scoredLyricCandidateResult.ConsensusPeers 抄进来,服从"只写不读"铁律。
	ConsensusPeers []string `json:"consensus_peers,omitempty"`
	// MachineWitness:见 lyricCandidate.machineWitness:这份机器转写是谁的人工词作的证。
	MachineWitness string `json:"machine_witness,omitempty"`
}

// 决策存档的 path 取值全集。
//
// 新增一条**必须同时**在 App 侧 LyricsDecisionSheet.pathLabel 那个 switch 里补中文译名 ——
// 那边 default 分支是"原样显示原始值",漏了就是界面上直接印一个英文串给用户看。
// 加 manual-rematch 时就这么漏过一次(对拍反馈「这里的文案是否没做好中文的」)。
// lyricsDecisionPaths 那个测试守着这份清单,改了要一起改。
const (
	lyricsDecisionPathFirstResolve  = "first-resolve"       // 首次解析
	lyricsDecisionPathUpgrade       = "upgrade"             // 升级重试(本来有、想换更好的)
	lyricsDecisionPathRefill        = "refill"              // 补搜缺失歌词(本来一条都没搜到)
	lyricsDecisionPathRescore       = "rescore"             // 规则换版重选
	lyricsDecisionPathManualRematch = "manual-rematch"      // 用户点「重新自动匹配」那一次
	lyricsDecisionPathPeripheral    = "peripheral-backfill" // 补外围字段那一轮(条目原本没歌词时顺带收下)
	// 不是这条自己检索的(没有 buildLyricsDecision 那一轮),是从另一条搬来的:reused_from 记来源。
	lyricsDecisionPathCrossAlbumReuse  = "cross-album-reuse"  // 另一张专辑下的同一段录音
	lyricsDecisionPathArtistAliasReuse = "artist-alias-reuse" // KKBOX 同一首歌的另一种歌手写法(kkboxalias.go)
	// 歌曲实体同步过来的(songentityshare.go):共享组以整首歌重搜那一轮,reused_from 记搜的是哪条写法(就是这条时为空);
	// 或者手改原件的副本,reused_from 记原件。
	lyricsDecisionPathSongEntityShare = "song-entity-share"
)

// lyricsDecisionPaths 是上面那六条的清单,给测试用(见 lyricsdecisionpath_test.go)。
func lyricsDecisionPaths() []string {
	return []string{
		lyricsDecisionPathFirstResolve,
		lyricsDecisionPathUpgrade,
		lyricsDecisionPathRefill,
		lyricsDecisionPathRescore,
		lyricsDecisionPathManualRematch,
		lyricsDecisionPathPeripheral,
		lyricsDecisionPathCrossAlbumReuse,
		lyricsDecisionPathArtistAliasReuse,
		lyricsDecisionPathSongEntityShare,
	}
}

// buildLyricsDecision 把一轮完整评估固化成决策记录。picked 传 nil 表示没选出;
// applied 表示这次评估的胜者有没有真的写进缓存(见 lyricsDecision.Applied);extra 追加进决策日志那一行。
// key 是评估的那条条目的缓存 key(没有条目的一次性命令传空串),别传拿查询词拼的。
func buildLyricsDecision(
	path, key, artist, title, album string, durationSecs float64,
	scored []scoredLyricCandidateResult, picked *scoredLyricCandidateResult, applied bool, extra ...any,
) *lyricsDecision {
	d := newLyricsDecision(path, key, artist, title, album, durationSecs, scored, picked, applied)
	logLyricsDecision(d, picked, false, extra...)
	return d
}

// newLyricsDecision 同 buildLyricsDecision,只是不记决策日志:调用方自己按场合记(首次解析的先上屏
// 那一份,见 lyricsEntryFromScored)。
func newLyricsDecision(
	path, key, artist, title, album string, durationSecs float64,
	scored []scoredLyricCandidateResult, picked *scoredLyricCandidateResult, applied bool,
) *lyricsDecision {
	d := &lyricsDecision{
		Path:             path,
		entryKey:         key,
		DecidedAt:        time.Now().Unix(),
		ScoringVersion:   lyricsScoringVersion,
		ScoringRevision:  lyricsScoringRevision,
		QueryArtist:      artist,
		QueryTitle:       title,
		QueryAlbum:       album,
		DurationSecs:     durationSecs,
		SourcesResponded: lyricSourcesResponded(scored),
		Applied:          applied,
		Candidates:       make([]lyricsDecisionCandidate, 0, len(scored)),
	}
	if picked != nil {
		d.Winner = picked.Source
		// 只记**胜者**那条的来路:候选里混着两轮的结果,记"这一批里有人走过反查"没有意义,
		// 要回答的问题是"当前这份歌词是不是那么来的"。
		d.RetryMethod, d.CorrectedTitle = picked.RetryMethod, picked.RetriedTitle
	}
	for i := range scored {
		c := &scored[i]
		d.Candidates = append(d.Candidates, lyricsDecisionCandidate{
			Source:                     c.Source,
			Score:                      c.Score,
			ScoreTerms:                 c.ScoreTerms,
			Title:                      c.Title,
			Artist:                     c.Artist,
			Album:                      c.Album,
			CoverURL:                   c.CoverURL,
			SourceReportedDurationSecs: c.SourceReportedDurationSecs,
			HasWordTiming:              c.HasWordTiming,
			Instrumental:               c.Instrumental,
			TrackFoundNoLyrics:         c.TrackFoundNoLyrics,
			PlayerInstrumental:         c.PlayerInstrumental,
			BakedTranslationLines:      c.BakedTranslationLines,
			ConsensusPeers:             c.ConsensusPeers,
			MachineWitness:             c.MachineWitness,
		})
	}
	d.WinnerArtist = decisionWinnerArtist(d)
	return d
}

// decisionWinnerArtist 取胜者那条候选所报的歌手名:有 WinnerArtist 就用它,否则在候选里找第一条
// Source == Winner 的(两个读者 albumhint / learnedartistalias 原来就是这么找的,口径不变)。
func decisionWinnerArtist(d *lyricsDecision) string {
	if d == nil || d.Winner == "" {
		return ""
	}
	if d.WinnerArtist != "" {
		return d.WinnerArtist
	}
	for _, c := range d.Candidates {
		if c.Source == d.Winner {
			return strings.TrimSpace(c.Artist)
		}
	}
	return ""
}

// decisionSongDurationSecs:这份判决里「歌曲版」的时长 —— 胜出候选的来源自报的曲长,没有就取全部候选的中位数,
// 都没有返回 0。给 MV 用:MV 的时长带着片头片尾,不是这首歌的长度。App 侧 MusicVideoTimeline.songDurationSecs
// 同一套取法,两边一起改。
func decisionSongDurationSecs(d *lyricsDecision) float64 {
	if d == nil {
		return 0
	}
	if len(d.Candidates) == 0 && d.SongDurationSecs > 0 {
		return d.SongDurationSecs
	}
	var all []float64
	for _, c := range d.Candidates {
		if c.SourceReportedDurationSecs <= 0 {
			continue
		}
		if d.Winner != "" && c.Source == d.Winner {
			return c.SourceReportedDurationSecs
		}
		all = append(all, c.SourceReportedDurationSecs)
	}
	if len(all) == 0 {
		return 0
	}
	sort.Float64s(all)
	return all[len(all)/2]
}

// lyricsDecisionLogMaxCandidates:一行日志里最多列几个候选,多出来的折成 "+N"。
// 源本身有十一个,别名轮还会给同一个源带回好几条,不封顶单行能冲到几百字节。
const lyricsDecisionLogMaxCandidates = 12

// lyricsDecisionIsPlaying:这条决策评估的是不是在播那首(playingKey 是 poller 记下的那条)。只比条目的 key,别拿 QueryArtist /
// QueryTitle / QueryAlbum 比:它们改写过,繁体标签对不上,括号里不同的两首又会混成一首。见 09 章决策 563。
func lyricsDecisionIsPlaying(d *lyricsDecision, playingKey string) bool {
	return d.entryKey != "" && d.entryKey == playingKey
}

// lyricsDecisionPlayingNow:这条决策评估的是不是此刻在播那首。
func lyricsDecisionPlayingNow(d *lyricsDecision) bool {
	cur := enrichPlayingKey.Load()
	return cur != nil && lyricsDecisionIsPlaying(d, *cur)
}

// logLyricsDecision 把一份决策压成一行日志。
//
// 为什么要有这一行:缓存里的 lyrics_decision 只留最近一次、下一轮就被覆盖,而
// lyrics_decision_trace 那份流水账默认是关的 —— 于是"这首歌的歌词为什么是这一份"
// 在 lyrimuse.log 里根本查不到,偏偏这是用户报障里最常见的一类。首次解析尤其要紧:
// 缓存永久保留,那一刻的运气就是这首歌以后一直显示的东西。
//
// 打在这里而不是五个调用点各写一遍 —— 这是它们唯一的汇聚点,各写一遍迟早漏掉一条路径。
// 这不违反文件头铁律 2「只写不读」:那条说的是解析逻辑不许拿决策当输入反过来影响行为,
// 写进日志不参与任何判断。
// quiet:这一行落 Debug。extra 追加在 candidates 之前。
func logLyricsDecision(d *lyricsDecision, picked *scoredLyricCandidateResult, quiet bool, extra ...any) {
	// 按分数降序列候选,好回答"为什么没选第二名"。排的是索引,d.Candidates 本身的顺序
	// 要原样进缓存,不能在这里被重排。
	order := make([]int, len(d.Candidates))
	for i := range order {
		order[i] = i
	}
	sort.SliceStable(order, func(a, b int) bool {
		return d.Candidates[order[a]].Score > d.Candidates[order[b]].Score
	})
	var sb strings.Builder
	for n, i := range order {
		if n == lyricsDecisionLogMaxCandidates {
			fmt.Fprintf(&sb, " +%d", len(order)-n)
			break
		}
		if n > 0 {
			sb.WriteByte(' ')
		}
		fmt.Fprintf(&sb, "%s:%d", d.Candidates[i].Source, d.Candidates[i].Score)
	}

	winner, score := "(none)", 0
	if picked != nil {
		winner, score = picked.Source, picked.Score
	}
	playing := lyricsDecisionPlayingNow(d)
	attrs := []any{
		"path", d.Path,
		// playing:评估的是不是此刻在播的那首。预取、补空、全量扫库的决策都是 false。
		"playing", playing,
		"artist", d.QueryArtist,
		"title", d.QueryTitle,
		"album", d.QueryAlbum,
		"winner", winner,
		"score", score,
		// applied=false 意味着"评估过但没换" —— 光看 winner 会以为歌词换成了它。
		"applied", d.Applied,
		"responded", strings.Join(d.SourcesResponded, ","),
	}
	// 胜者是绕道搜出来的时候把来路带上:歌词张冠李戴多半就出在这儿。
	if d.RetryMethod != "" {
		attrs = append(attrs, "retry_method", d.RetryMethod)
	}
	if d.CorrectedTitle != "" {
		attrs = append(attrs, "corrected_title", d.CorrectedTitle)
	}
	attrs = append(attrs, extra...)
	// 没在播的歌的重新打分几乎都来自全量扫库,一轮上千条;明细已经存进条目(「解析决策」面板),
	// 换了源的另有一行 "lyrics rescore: … -> …"。这一类落 Debug。
	level := slog.LevelInfo
	if quiet || d.Path == lyricsDecisionPathRescore && !playing {
		level = slog.LevelDebug
	}
	slog.Log(context.Background(), level, "lyrics decision", append(attrs, "candidates", sb.String())...)
}
