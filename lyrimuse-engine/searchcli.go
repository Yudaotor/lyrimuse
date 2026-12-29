package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// runSearchLyricsCLI implements `lyrimuse-engine search-lyrics -artist ... -title ...
// -album ... -duration ...`: a one-shot, no-persistent-server way for desktop-lyrics
// to let the user manually re-search lyric candidates for a specific song (its
// "歌词管理" window's "联网搜索候选歌词" feature). It reuses scoredLyricCandidatesStreaming
// (enrich.go) — the exact same NetEase/QQ/酷狗/LRCLIB fetch-and-score logic the
// normal background auto-resolve path uses — so there is no second, drifting
// implementation of "how do we rank lyric sources" living in Swift.
//
// Prints one JSON object line (NDJSON, via repeated json.Encoder.Encode calls on the
// same stdout — each call already appends its own newline) per update instead of a
// single array at the end: the first line lands as soon as the first source answers,
// each later line is the full best-known-so-far ranked list including whichever
// sources have answered by then (see fetchScoredLyricCandidatesStreaming's onUpdate
// comment for why it's the whole list every time, not just the newly-arrived source),
// and the last line printed is the final result. Each line is a searchLyricsUpdate —
// not a bare candidates array (changed from bare array to this wrapper) —
// so the networkLooksDown signal can ride along with the candidates without a second,
// out-of-band channel. LyricsSearchService.swift reads stdout line by line as the
// process runs (not just at exit) and replaces its displayed list with each line's
// contents — that's the "陆陆续续出来" behavior instead of waiting for everything (or
// the 20s deadline) before showing anything. Never touches enrich-cache.json (that only
// happens if/when desktop-lyrics's existing EnrichCacheStore.saveEdit persists whichever
// candidate the user picks).
func runSearchLyricsCLI(args []string) {
	fs := flag.NewFlagSet("search-lyrics", flag.ExitOnError)
	artist := fs.String("artist", "", "track artist")
	title := fs.String("title", "", "track title")
	album := fs.String("album", "", "track album")
	duration := fs.Float64("duration", 0, "track duration in seconds (for duration-match scoring)")
	// -player:**这一刻在放的播放器** bundle id(com.apple.Music / com.tencent.QQMusicMac …)。
	// 只喂给同源加权那一项,见下面 setNativeLyricSourcesForPlayer 那处注释。缺省=不加分。
	player := fs.String("player", "", "bundle id of the player currently playing (for the same-source scoring term)")
	// -key:这首在缓存里的 key 原样(歌词管理、「搜索歌词…」窗口知道它)。给各源搜的歌名是剥过结尾说明括号、时长变体位的,
	// 拿它拼出来的 key 查不到按完整歌名建的条目(条目里存的检索歌名、YouTube Music 歌曲页、学署名都跟着丢)。缺省按三段拼。
	cacheKey := fs.String("key", "", "the track's cache key as stored (defaults to one built from artist/title/album)")
	if err := fs.Parse(args); err != nil {
		log.Fatalf("search-lyrics: %v", err)
	}
	if *title == "" {
		fmt.Fprintln(os.Stderr, "search-lyrics: -title is required")
		os.Exit(2)
	}

	// main() 的正常启动流程会在这之后才 loadFeatureFlags(...),但这条 CLI 子命令走的是
	// os.Args[1]=="search-lyrics" 的提前分支、马上 return,永远不会执行到那一行——
	// features 这个包级变量在这里还是零值(LyricsSources 是 nil map)。手动搜索要遵循
	// "歌词"设置里的"歌词来源"开关,所以这里必须按跟 main() 完全一致的默认路径规则自己
	// 加载一遍,不然下面过滤时 nil map 对任何 key 取值都是 false,会把全部源误判成
	// "没启用"、直接返回空列表。
	// 读回的播放状态那一拍(搜的正是在放的这首时按它纠偏时长,见下面 effectiveDuration)。
	var playing appPlaybackTick
	if configDir() != "" {
		cfgPath := filepath.Join(configDir(), "config.json")
		setFeatures(loadFeatureFlags(filepath.Join(filepath.Dir(cfgPath), clientName+"-features.json")))
		// 同理,MusicBrainz 的歌手别名缓存也得自己加载一遍。
		// retryArtistIdentities 会在没查到可用候选时拿 canonical 名再搜一次,而
		// artistAliasPath 为空的话这份缓存既不读也不写 —— 每开一次"搜索候选歌词"
		// 弹窗都要重新打一次 MusicBrainz(它自己还有节流,直接体现为用户多等)。
		loadArtistAliasCache(cacheFilePath(clientName + "-artist-alias-cache.json"))
		// 同理,MB 主名那份也要读 —— 这条 CLI 每次都是新进程,不读的话每开一次弹窗都要
		// 重打一次 MusicBrainz,撞上限速(1 req/s 按 IP,而节流是进程内的)就等于这轮
		// 别名兜底整个失效:表现是"同一首歌第一遍搜 0 条、再搜一遍就有"。
		loadMBPrimaryNameCache(cacheFilePath(clientName + "-artist-primary-cache.json"))
		// Apple 目录锚点那份也读:手动搜索走的是独立进程,不读的话
		// appleCatalogSearchIdentities 恒为空,「联网搜索候选歌词」拿不到常驻实例已经
		// 攒下的权威署名,名次又会跟自动决策对不上(跟 nativeLyricSource 那个坑同型)。
		loadAppleCatalogCache(filepath.Join(filepath.Dir(cfgPath), clientName+"-apple-catalog-cache.json"))
		// 同理,Apple 各商店曲目署名那份也要读——道理跟上面 MB 主名那段一样,这条 CLI
		// 每次都是新进程,不读的话每次开弹窗都要重新打几次 iTunes Search。
		loadAppleStorefrontArtistCache(cacheFilePath(clientName + "-apple-storefront-artist-cache.json"))
		// 同一次商店遍历的第二个产物(这一条录音在原产地商店的曲名)**单独一份**、也必须在这里
		// 读 —— 这条 CLI 在 main() 里 flag.Parse() **之前**就分支走掉了(见 main.go 那个
		// os.Args[1] == "search-lyrics" 分支),常驻那边的加载点它一行都够不到。漏了不会报错,
		// 只会让每次开弹窗都重打两次 iTunes(就这么漏过一次,靠"缓存文件压根没生成"
		// 才发现)。见 appleStorefrontCanonicalTitle。
		loadAppleStorefrontTitleCache(cacheFilePath(clientName + "-apple-storefront-title-cache.json"))
		// 同理,QQ 音乐歌手搜索建议那份缓存也要读——retryArtistIdentities/
		// resolveGenericArtistCanonicalName 都会用到,不读的话每次开弹窗都要重新打一次
		// QQ smartbox。
		loadQQArtistNameCache(cacheFilePath(clientName + "-qq-artist-name-cache.json"))
		// 同理,enrich 缓存本身也要读:retryArtistIdentities 新增的
		// learnedSourceArtistAlias 那一档,证据就在这份缓存里(同一歌手别的歌成功解析时
		// 源那边署的名)。不读的话它在手动搜索里恒为空 —— 而"播放器把歌手名本地化了"
		// (王子=Prince)恰恰是用户最会跑来手动搜一把的场景,这一档在那时缺席等于白加;
		// 顺带也会重蹈上面 Apple 目录锚点/同源加权那两段警告的覆辙:弹窗的名次跟自动
		// 决策对不上。 这条 CLI **只读不写**这份缓存(整条搜索链路不碰 commitEnrichEntry),
		// 不会跟常驻引擎抢写同一个文件。
		// 正文不读:这条路径只用条目的元数据(判决记录里的署名、存下的搜索歌名 / 视频 id)。重音字母旁多切空格的第二级证据
		// 读常驻引擎落盘的那份词表;没有(引擎还没跑过)才退回读正文、自己建(见 accentWordsFileName)。
		cachePath := filepath.Join(filepath.Dir(cfgPath), clientName+"-enrich-cache.json")
		if loadAccentCacheWordsFile(cacheFilePath(accentWordsFileName)) {
			loadEnrichCacheMetaReadOnly(cachePath)
		} else {
			loadEnrichCacheReadOnly(cachePath)
			refreshAccentCacheWords()
		}
		// 跟常驻引擎同一份对外限流窗口(iTunes / Last.fm / MusicBrainz 被 429 / 503 后的停手时刻,见 sharedcooldown.go):
		// 不设的话这条子进程既看不到常驻那边刚记下的窗口、照打,自己撞上的也不留给别人。
		setSharedCooldownPath(filepath.Join(filepath.Dir(cfgPath), clientName+"-outbound-cooldowns.json"))
		// 常驻引擎存着的反爬暂停(被拦后停 15 分钟～4 小时,见 sourcebreaker.go)只读读进来:暂停期里手动搜索照样不去碰它。
		// 不写回 —— 存盘那份归常驻进程,两个进程各写各的会互相盖掉。
		loadLyricSourceBlocksReadOnly(filepath.Join(filepath.Dir(cfgPath), lyricSourceBlocksFileName))
		// 歌词源的小时 / 每日额度跟常驻引擎记在同一份文件里:这里发的请求一样算数,那边记下的用完了这里也不问(sourcedayquota.go)。
		useSharedLyricSourceQuota()
		// 开着的歌词源插件在发任何请求之前登记好;这个进程拉起的 plugin-host 结束前收掉(pluginloader.go)。
		defer loadLyricPluginsOnce(true)()
		// AMLL 索引只读磁盘上那份,核对交给常驻引擎(见 amllIndexRefreshEnabled)。
		amllIndexRefreshEnabled.Store(false)
		// 搜的是正在放的这首时,播放器给的身份照常驻进程那样记下,见 notePlaybackIDsFromAppState。
		playing = notePlaybackIDsFromAppState(filepath.Join(filepath.Dir(cfgPath), clientName+"-playback-state.json"), time.Now(), searchAppPlaybackJudge())
		// 补:main 在 loadFeatureFlags 之后紧跟着有这一行,而这条 CLI 子命令
		// 在那之前就 return 了 —— 于是 match.go 里那个包级 nativeLyricSources 一直是空集,
		// "与当前播放器同源 +250"(match.go 的 sameSourceAsPlayer 档)在手动搜索里**恒为 0**。
		// 后果不是"少一点分"而是排序口径不同:冠亚军分差中位只有 22 分、74% 的歌 ≤40 分,
		// 250 分足以翻盘(qq 与 kugou 的分差常年只有 9 分)。所以在此之前,「联网搜索候选歌词」
		// 展示的名次跟引擎自动决策的名次对不上,用 QQ/网易云/酷狗 听歌的用户尤其明显。
		// 同源加权的判据:按调用方(Swift 侧「歌词管理」/「解析决策」)传进来的**当前
		// 播放器 bundle id** 设。 不能像之前那样按 features().Players 设 ——
		// 那是"用户勾了哪些播放器",不是"现在在放哪个",全勾的用户会让三个源同时拿到
		// +250(见 match.go 里 nativeLyricSources 的注释)。
		//
		// -player 缺省(老版本 App、或调用方拿不到当前播放器)时是空串,`playerForBundleID`
		// 认不出、集合为空 —— 这一项不加分。宁可少加一项也不要加错:补
		// nativeLyricSources 那次要修的是"手动搜索的名次跟自动决策对不上",而**加错**同样
		// 会造成对不上,还多一层"错得理直气壮"。
		// 设在 notePlaybackIDsFromAppState 之后:Serato 放 Apple Music 流媒体时同源要按 Apple Music 算,得先从播放状态认出来。
		setNativeLyricSourcesForPlayer(*player)
	}

	// 跟 enrich.go 的 resolveTrackEnrichment 同一个理由:NetEase/QQ/酷狗/LRCLIB 的
	// 搜索索引是简体中文,本地 Apple Music 标签若是繁体(比如"周杰倫"),繁体原文直接
	// 发起搜索请求会查不到任何候选——这个 CLI 子命令是 desktop-lyrics"联网搜索候选
	// 歌词"功能唯一的数据来源,不经过 resolveTrackEnrichment,必须单独转换一遍,不能
	// 指望那边的修复覆盖到这里。
	// 歌词管理对时长变体条目(「歌名~dur2」)开面板时,歌名带着缓存键里的消歧位:交给各源的去掉它,查缓存仍按原样。
	queryTitle := titleWithoutDurationVariant(*title)
	// 一次性 CLI 命令,没有可以取消它的交互界面,context.Background() 就够。
	searchCtx := withManualLyricSearch(context.Background())
	// 用 Kaset 放过的歌,lyricfind 按缓存里存的 YouTube Music 歌曲页取(ytmusicVideoLyric),跟自动解析同一个口径。
	key := enrichKey(*artist, *title, *album)
	if *cacheKey != "" {
		key = *cacheKey
	}
	enrichMu.Lock()
	searchCtx = withCachedSongLanguageLocked(searchCtx, key)
	searchCtx = withCachedYouTubeMusicVideoIDLocked(searchCtx, key)
	storedSearchTitle := enrichCache.at(key).LyricsSearchTitle
	listedAlbum := enrichCache.at(key).YouTubeMusicAlbum
	enrichMu.Unlock()
	// 播放器没报专辑时拿 YouTube Music 登记的专辑去搜、去打分,跟自动解析同一个 lyricsSearchAlbum:不然同一首 Kaset 的歌
	// 在这里的名次和专辑分会跟自动解析对不上。
	searchAlbum, _ := lyricsSearchAlbum(searchCtx, *album, listedAlbum, *duration, *artist, queryTitle)
	sArtist, sTitle, sAlbum := searchQueryFields(*artist, queryTitle, searchAlbum)
	// 举例(方大同《Lovers Policy》案):这条 CLI 拿到的 -duration 来自
	// 调用方(Swift 侧「歌词管理」列表的 Summary.durationSecs),而那个值只在**这首歌
	// 已经成功解析过一次**时才有——一首从来没成功过的歌(比如这首,「关键字」反查轮几次
	// bug 修复之前一直卡在 0 候选)缓存里压根没有 duration_secs/resolved_duration_secs
	// 字段,传进来的就是 0。而时长偏偏是 scoreLyricCandidateDetailed 打分、以及标题反查轮
	// (retryTitleFromAlbumDetailed/retryTitleFromArtistSearchDetailed,两者开头都是
	// `durationSecs <= 0` 直接返回 false)**唯二**用来判定"网易云专辑里这条曲目是不是
	// 我们要找的这首"的硬信号——duration=0 会让这一整套机制全体失效,不是"差一点找不到"
	// 而是"这条路直接被堵死",症状是弹窗每次都显示"七个源都没找到可用的候选"、无论重试
	// 多少次都一样(这正是本例的真实症状,反复排查了好几轮才在这里发现根子)。
	//
	// 修法:duration 缺失时,问一次 Apple 目录要一个真实时长兜底——resolveAppleMusicMatch
	// 本来就会因为「App 联动跳转链接」「搜索候选歌词弹窗的通用封面」这两个目的对几乎每首
	// 歌都查一遍(CN+US 两个商店,按专辑名精确定位那条兜底本就在查曲目表、天然带着
	// trackTimeMillis),这里只是多读一个之前没读的字段,不多发请求。
	effectiveDuration := *duration
	// 搜的是 Apple Music 在放的空间音频版、调用方给的是那一版的时长:按目录里这一首的时长搜,跟自动解析一样(见 searchPlayingCatalogDuration)。
	if d, ok := searchPlayingCatalogDuration(playing, *artist, *title, *album, effectiveDuration); ok {
		log.Printf("search-lyrics: caller length %.3fs differs from the Apple catalog length, searching at %.3fs", effectiveDuration, d)
		effectiveDuration = d
	}
	if effectiveDuration <= 0 {
		if m := appleMusicMatchCached(context.Background(), sArtist, sTitle, sAlbum, 0); m.durationSecs > 0 {
			log.Printf("search-lyrics: duration missing from caller, recovered %.3fs from Apple catalog", m.durationSecs)
			effectiveDuration = m.durationSecs
		}
	}
	enc := json.NewEncoder(os.Stdout)
	var appleTitle, appleAlbum string
	// 轮次推导状态,语义见 searchLyricsUpdate.Round 的注释。emit 的调用是串行的
	// (fetchScoredLyricCandidatesStreaming 里是单个收集 goroutine 在发,兜底轮之间
	// 也是顺序执行),这两个变量不需要锁。
	round, lastDone := 1, 0
	// 中途显示过、被判废的候选(按源记最后一次):补查轮在中途把它们并进了列表,收尾时没采用那一轮的话最终结果里没有它们,
	// 弹窗上会先出现、最后又消失。最终那一行把这些源接回去(只接最终结果里没有的源、只接判废的,名次不变)。
	shownRejected := map[string]scoredLyricCandidateResult{}
	var shownRejectedOrder []string
	emit := func(_ neteaseInfo, results []scoredLyricCandidateResult, done, total int) {
		if done < lastDone {
			round++
		}
		lastDone = done
		for _, r := range results {
			if r.Score >= 0 || r.Instrumental || r.TrackFoundNoLyrics {
				continue
			}
			if _, ok := shownRejected[r.Source]; !ok {
				shownRejectedOrder = append(shownRejectedOrder, r.Source)
			}
			shownRejected[r.Source] = r
		}
		// networkLooksDown 跟候选一起带上:各源都没查到时,弹窗要分清是这首歌真的没有网络歌词,还是网络整体不通、
		// 请求全部发不出去,两种给不同的提示文案(见 networkobs.go)。
		update := searchLyricsUpdate{
			Candidates:               withCandidateSongLanguage(filterEnabledLyricSources(results)),
			NetworkLooksDown:         networkLooksDown(),
			SourcesDone:              done,
			SourcesTotal:             total,
			Round:                    round,
			AppleTitle:               appleTitle,
			AppleAlbum:               appleAlbum,
			SourceFailureReasonCodes: lyricSourceFailureReasons(results),
			SourceResumeAt:           lyricSourceResumeAts(results, lyricSourceEnabled, time.Now()),
			TracksFoundNoLyrics:      tracksFoundNoLyrics(results),
		}
		for _, r := range results {
			if r.Instrumental {
				update.Instrumental = true
			}
		}
		if err := enc.Encode(update); err != nil {
			log.Fatalf("search-lyrics: encode results: %v", err)
		}
	}
	// 歌手别名解析**预热**:跟第一轮搜索并发跑,把 MusicBrainz 那趟网络往返
	// 藏进第一轮那 20 秒总截止里。
	//
	// 为什么只在这条 CLI 上做:常驻端走 resolveTrackEnrichment,那边 `e.CanonicalArtist =
	// canonicalArtistViaMusicBrainz(...)` 早就把这份缓存捂热了;而这条子命令是**每点一次
	// 「搜索候选歌词」就新起一个进程**,进程内缓存永远从空开始 —— 于是每点一次都要在
	// 第一轮跑完之后再串行等一趟 MusicBrainz。
	//
	// 实测(DAOKO×米津玄師《打上花火》,逐条打时间戳):第一轮 20.03s 撞满总截止 → 26.03s
	// 才等到 `musicbrainz.org/ws/2/artist/ FAILED after 6001ms: context deadline exceeded`,
	// 整整 6 秒纯串行等待。而 MusicBrainz 这阵子本来就慢:同一时刻直连探测三次是
	// 5.60s / 2.99s / 11.51s(超时),6 秒的客户端上限经常撞满,不是偶发。
	//
	// **不多打一次请求**:`retryArtistIdentities` 本来就会在别名轮被调用(enrich.go 里
	// `dedupeArtistIdentities(...)` 那一行),这里只是把同一次调用提前到第一轮开始时发起,
	// 结果落进那几份带锁的进程内缓存(artistAliasCache / mbPrimaryNameCache /
	// qqArtistNameCache),别名轮再调时直接命中。查到非空还会落盘,下次点搜索也省了。
	//
	// 用 fire-and-forget 而不是等它:预热**失败或没跑完都不该拖慢搜索**。它和别名轮那次调用可能撞上、各发一次
	// MusicBrainz(缓存检查不带 in-flight 去重;首轮常常两三秒就结束,别名轮紧跟着开始):两次会被 musicbrainzThrottle
	// 串开、相隔 1.1s,MusicBrainz 这时已经在共享窗口里停手的话两次都不发(见上面 setSharedCooldownPath),不会放大成请求风暴。
	go retryArtistIdentities(context.Background(), sArtist)

	searchCtx = withSearchQueryOriginal(searchCtx, *artist, queryTitle, searchAlbum)
	// 这条子命令没有 lyricSourceRound:给这一次搜索挂一个记号,歌词源插件在首轮、别名轮里各出一次错时只算一次(pluginhealth.go)。
	searchCtx = withLyricLookup(searchCtx)
	// 这首在缓存里有条目时,学署名同样不拿它自己的署名给它当别名。
	searchCtx = withLearnedAliasSelf(searchCtx, key)
	// 条目里记着带编号的歌名时,跟自动解析一样交给各歌词源(见 withLyricSourceTitle);改过歌名再搜的对不上 key,不带。
	searchCtx = withLyricSourceTitle(searchCtx, lyricSearchTitleOrStored(searchCtx, storedSearchTitle, queryTitle), *artist, queryTitle, searchAlbum)
	_, results := scoredLyricCandidatesStreaming(searchCtx, sArtist, sTitle, sAlbum, effectiveDuration, emit)
	// 按这个时长一个能用的都没有:换个时长再搜一轮,搜到的判成「时长跟正在放的对不上」落进弹窗「不可用」那组,
	// 能预览、能手动采用。播放器报的时长不准时,不然弹窗上一条都没有、看不出是时长挡掉的。换的时长取 Apple 目录里
	// 这首的(跟这个差得多才用),查不到就不带时长:不带时长时标题反查和几家按时长挑结果的那几步都用不上,常常还是空。
	// 见 11 章决策 159。
	if effectiveDuration > 0 && !manualSearchFoundUsable(results) {
		retryDuration := 0.0
		if m := appleMusicMatchCached(context.Background(), sArtist, sTitle, sAlbum, 0); durationOffRetryUsable(m.durationSecs, effectiveDuration) {
			retryDuration = m.durationSecs
		}
		log.Printf("search-lyrics: no usable candidate at %.3fs, searching again at %.3fs", effectiveDuration, retryDuration)
		_, loose := scoredLyricCandidatesStreaming(searchCtx, sArtist, sTitle, sAlbum, retryDuration,
			// 中途那几行也并上第一轮判废的:弹窗按每一行整份替换列表,只交这一轮的话第一轮那几条在补搜的十来秒里会消失,
			// 收尾才回来(11 章决策 160)。
			func(ne neteaseInfo, rs []scoredLyricCandidateResult, done, total int) {
				emit(ne, mergeDurationOffRound(results, durationOffRound(rs)), done, total)
			})
		results = mergeDurationOffRound(results, durationOffRound(loose))
	}
	// 苹果侧元数据:搜索里的 applecover goroutine 用同一组关键词查过、通常已写热
	// appleURLCache(同 key)。这里**只读缓存**——查无此歌时它不写缓存,真去查会在
	// "这轮搜索结束了"那行之前同步重跑一整轮 CN+US 搜索,把收尾挂住几秒(审阅);
	// 这两个字段是给下一轮评测攒的数据,缺一次无妨,不值得让用户等。
	appleMatch := appleMusicMatchCachedOnly(sArtist, sTitle, sAlbum)
	appleTitle, appleAlbum = appleMatch.title, appleMatch.album
	// 保底再打印一次最终结果——通常这跟 emit 在最后一个源到达时已经打过的那一行内容
	// 完全一样(纯防御性的重复),唯一真正需要它的场景是:20 秒兜底超时在第一个源都还
	// 没回来时就已经触发(全部源异常缓慢),这种极端情况下循环里的 emit 一次都没
	// 被调用过,不能让 Swift 那边一行 stdout 都收不到、误判成"进程没有任何输出"。
	// 这一行代表"这轮搜索结束了",所以进度直接报满 —— 即便是 20 秒兜底超时提前收场,
	// 也不该让弹窗停在 3/5 让人以为还在查(真正"还在查"由进程是否退出决定,见 Swift 侧)。
	have := map[string]bool{}
	for _, r := range results {
		have[r.Source] = true
	}
	for _, s := range shownRejectedOrder {
		if !have[s] {
			results = append(results, shownRejected[s])
		}
	}
	emit(neteaseInfo{}, results, enabledLyricSourceCount(), enabledLyricSourceCount())
}

// manualSearchFoundUsable:手动搜索这一轮启用的源里有没有一条能自动选用的候选(分数不是 -1、有歌词正文)。纯音乐标记算「有结论」,
// 也当有:那时不该再换时长搜一轮。要传没过滤的结果:filterEnabledLyricSources 先把纯音乐标记删了(11 章决策 169)。
func manualSearchFoundUsable(results []scoredLyricCandidateResult) bool {
	for _, r := range results {
		if !lyricSourceEnabled(r.Source) {
			continue
		}
		if r.Instrumental || (r.Score >= 0 && !r.TrackFoundNoLyrics && strings.TrimSpace(r.Lyrics) != "") {
			return true
		}
	}
	return false
}

// durationOffRound 把换了时长那一轮搜到的能用候选改判成 scoreRejectSourceDurationOff(分数 -1,原因只留这一条):
// 弹窗把它们放进「不可用」那组,自动匹配不选。别的(本来就判废的、纯音乐、有歌无词)原样留着。不改传进来的切片。
func durationOffRound(results []scoredLyricCandidateResult) []scoredLyricCandidateResult {
	out := make([]scoredLyricCandidateResult, len(results))
	copy(out, results)
	for i := range out {
		r := &out[i]
		if r.Instrumental || r.TrackFoundNoLyrics || r.Score < 0 || strings.TrimSpace(r.Lyrics) == "" {
			continue
		}
		r.Score = -1
		r.ScoreTerms = []scoreTerm{{Kind: scoreRejectSourceDurationOff}}
	}
	return out
}

// durationOffRetryUsable:Apple 目录给的时长能不能拿来补搜 —— 有,而且跟播放器报的差出 durationMismatch 那一截
// (差不多的话换了也是同样的结果)。纯函数。
func durationOffRetryUsable(catalog, playing float64) bool {
	return catalog > 0 && durationMismatch(catalog, playing)
}

// mergeDurationOffRound:换了时长那一轮的结果在前,第一轮里那一轮没有的源(判废的那些)接在后面,同一个源只留一条。
func mergeDurationOffRound(first, loose []scoredLyricCandidateResult) []scoredLyricCandidateResult {
	out := append([]scoredLyricCandidateResult{}, loose...)
	have := map[string]bool{}
	for _, r := range loose {
		have[r.Source] = true
	}
	for _, r := range first {
		if !have[r.Source] {
			out = append(out, r)
			have[r.Source] = true
		}
	}
	return out
}

// searchLyricsUpdate 是 search-lyrics 每行 stdout 输出的实际结构——从裸
// candidates 数组改成这个包一层的对象,好让 networkLooksDown 这个信号跟候选列表一起
// 传给 Swift 那边,不用另开一条带外的信息通道。字段名用大写导出是 encoding/json
// 序列化的要求,LyricsSearchService.swift 那边按同样的字段名(小写开头,Swift 惯例)
// 解码。
type searchLyricsUpdate struct {
	Candidates       []scoredLyricCandidateResult `json:"candidates"`
	NetworkLooksDown bool                         `json:"networkLooksDown"`
	// 歌词源的完成进度,给弹窗显示 (X/Y)——语义见 lyricSearchUpdateFunc 的注释。
	SourcesDone  int `json:"sourcesDone"`
	SourcesTotal int `json:"sourcesTotal"`
	// Round:第几轮全源检索,从 1 开始。scoredLyricCandidatesStreaming 的兜底轮(首歌手变体/别名/标题
	// 反查,见 enrich.go)每轮都是一次完整的全源扫荡,SourcesDone 每轮从 0 重新数——
	// 这不是 bug 是设计(每轮真的把全部源都重新问了一遍),但弹窗上只见数字回跳、
	// 不见轮次,读起来像出了错。轮次在 emit 那里从"done 比上一行小"推导(单轮内 done
	// 单调不减,回跳只可能是新一轮开始),不用把轮次序号穿透进 enrich.go 的每层闭包。
	Round int `json:"round"`
	// 的透传字段,给下一轮打分维度评测攒数据(Swift 端不认识就忽略,无影响):
	// AppleTitle/AppleAlbum:iTunes(第六方,不与五歌词源共享曲库)匹配到的歌名/专辑名,
	// 只在最终那行输出上带(拿的是搜索过程中 applecover goroutine 已写热的同 key 缓存,
	// 不多打网络);Instrumental:有源明确说这首歌是纯音乐(独立字段,不再只靠
	// Score:-1 哨兵行传递,消费端能与普通 reject 可靠区分)。
	AppleTitle string `json:"appleTitle,omitempty"`
	AppleAlbum string `json:"appleAlbum,omitempty"`
	// SourceFailureReasonCodes:哪些没给出候选的源,查得到失败原因——两层:具体原因只覆盖
	// 已经接了诊断旁路的那几个源(各自的 xxxLastFailureReasonNow,给 test-lyric-sources 用的同一套旁路,见
	// testlyricsourcescli.go 的排查记录);传输层通用原因(dns_failed /
	// connect_failed / server_error)对任何一个 HTTP 响应都没拿到的源都会报。两层都没命中的
	// 源不在这个 map 里出现——Swift 侧对没出现的源如实显示"未给出候选"，不编一个没核实过的理由。
	// key 是源名(跟 candidates 里的 source 同一套),value 是**稳定代码**,不是文案
	// (从 SourceFailureReasons 改名——见 lyricsourcefailure.go 头注,人话交给
	// Swift 侧的 LyricSourceFailureReason.text(forCode:) 按 App 界面语言翻译)。
	SourceFailureReasonCodes map[string]string `json:"sourceFailureReasonCodes,omitempty"`
	// SourceResumeAt:SourceFailureReasonCodes 里报 daily_quota_exhausted 的源几点恢复(unix 秒)。见 09 章决策 387。
	SourceResumeAt map[string]int64 `json:"sourceResumeAt,omitempty"`
	// Instrumental:有源明确断言"这首本来就没有词"(lrclib / 网易云 / QQ 都可能给,
	// 见第 09 章「纯音乐标记的三个来源」)。
	Instrumental bool `json:"instrumental,omitempty"`
	// TracksFoundNoLyrics:这一轮里"曲库里有这首歌、但平台上没有歌词文本"的那几个源
	//。空 = 没有任何源给出这个结论。
	//
	// 为什么**不**塞进上面的 SourceFailureReasonCodes:那个 map 的语义是"这个源坏了"
	// (限流 / DNS 不通 / 5xx / 换不到 token),Swift 侧会把它显示成橙色的故障说明。而这里
	// 是**查成功了**的结论 —— 混进去等于告诉"源出问题了",跟事实相反。deezer.go 的头注
	// 早就把这条边界写死过一次:「"这首歌没有歌词"是正常结果,不往这里记,报上去会让用户
	// 以为源坏了」。所以走独立字段,跟 Instrumental 同构。
	TracksFoundNoLyrics []trackFoundNoLyrics `json:"tracksFoundNoLyrics,omitempty"`
}

// trackFoundNoLyrics 是一个源"我这儿有这首歌,但没有词"的完整说法:除了是哪个源,还带上
// 它**实际匹配到的**曲目元数据。带元数据不是锦上添花 —— 用户看到"没搜到歌词"时的第一个
// 疑问是"是不是搜错歌了",把匹配到的歌名/歌手/专辑/时长摆出来才答得上这个问题(这正是
// 那次用户提问的起点:网易云和 QQ 明明四项全中,界面上却完全看不出来)。
//
// 各字段都可能为空/0(源没给),Swift 侧按有什么显示什么。
type trackFoundNoLyrics struct {
	Source       string  `json:"source"`
	Title        string  `json:"title,omitempty"`
	Artist       string  `json:"artist,omitempty"`
	Album        string  `json:"album,omitempty"`
	DurationSecs float64 `json:"durationSecs,omitempty"`
}

// filterEnabledLyricSources drops candidates from sources the user disabled via
// the "歌词"设置's "歌词来源" toggles (features().LyricsSources) — mirrors
// pickLyricCandidate's filtering for the automatic resolve path, so manual search
// and automatic resolve now agree on which sources are in play. Falls back to
// returning everything unfiltered only if features().LyricsSources somehow ended up
// empty (should not happen in practice — loadFeatureFlags always resolves it to
// all-four-enabled when unset, see resolveLyricsSources — this is just a safety
// net against showing zero candidates instead of trusting a genuinely-empty map).
//
// 顺带把 Instrumental 标记条目也过滤掉——那不是一条真的候选歌词,
// 是"lrclib 说这首歌是纯音乐"这个信号借 scored 列表搭车传出来的(见
// scoredLyricCandidateResult.Instrumental 定义处的注释),"歌词管理"的手动搜索弹窗
// 只该看到真正可以点选采用的候选,不该多出一行歌词是空的、点了也没用的候选。
func filterEnabledLyricSources(results []scoredLyricCandidateResult) []scoredLyricCandidateResult {
	filtered := make([]scoredLyricCandidateResult, 0, len(results))
	for _, r := range results {
		if r.Instrumental {
			continue
		}
		// "曲库里有这首歌、但平台没有歌词"的搭车标记同理:它不是一条候选,不能显示成一条
		// 空歌词的候选行,也不该让这个源在弹窗里被算成"已给出候选"(Swift 侧的
		// respondedSources 正是从这份过滤后的列表反推的)。它走 update 里自己的字段。
		if r.TrackFoundNoLyrics {
			continue
		}
		if !lyricSourceEnabled(r.Source) {
			continue
		}
		filtered = append(filtered, r)
	}
	return filtered
}

// tracksFoundNoLyrics 从这一轮的打分结果里摘出"曲库里有这首歌、但平台上没有歌词文本"
// 的那几个源,连同它们各自匹配到的曲目元数据,给「搜索候选歌词」弹窗用。
//
// 只报**启用**的源:关掉的源这一轮不发请求(见 lyricSourceFailureReasons 里同款理由),
// 表里出现它只可能是别处留下的。顺序跟 noLyricsMarkers 一样按固定源序,不跟到达序走。
func tracksFoundNoLyrics(results []scoredLyricCandidateResult) []trackFoundNoLyrics {
	var out []trackFoundNoLyrics
	for _, r := range results {
		if !r.TrackFoundNoLyrics || !lyricSourceEnabled(r.Source) {
			continue
		}
		out = append(out, trackFoundNoLyrics{
			Source:       r.Source,
			Title:        r.Title,
			Artist:       r.Artist,
			Album:        r.Album,
			DurationSecs: r.SourceReportedDurationSecs,
		})
	}
	return out
}

// lyricSourceFailureReasons 给"搜索候选歌词"弹窗的"歌词源可用情况"明细用——
// 对每一个**这一轮没给出候选**的源,
// 查一下有没有已知的具体失败原因,查得到才放进返回的 map。返回值的 value 是**稳定
// 代码**,不是文案,见 lyricsourcefailure.go 头注。
//
// 两层:① 具体失败原因,只覆盖接了失败诊断的那几个源(实现 FailureDiagnoser 的,跟 test-lyric-sources 问的是同一个
// 方法);② 传输层通用原因,对任何源:这一轮一个 HTTP 响应都没拿到的,
// 报 dns_failed / connect_failed / server_error(sourcebreaker.go 的 transportFailureCodes)。
// 两层都没命中的源(比如拿到了 200 / 404 但没这首歌)不在返回的 map 里 —— 那就是真的"未给出
// 候选",Swift 侧照实显示,不编一个没核实过的理由。
//
// **原因 ≠ 没给出候选的原因**:网易云那一条还要过 `neteaseSawSuccessNow()`(在它的 DiagnosedFailure 里)——
// 这一轮它只要成功答过一次,就不把限流报上去。实测对照见 netease.go 里那个函数的头注(同一分钟两次搜索:
// 两次都吃了 405,其中一次照样给出 4 条候选)。其余几个源没有这个信号。
//
// 各源的 DiagnosedFailure 读的是**进程级**"这次进程生命周期里最近一次识别出的
// 失败原因",不是专门为"这一轮搜索"重新打点的——但 search-lyrics 本来就是一次性短命进程
// (每次手动搜索都是全新进程),这次搜索期间对该源发起的请求要是真的撞上了已识别的失败
// 模式,原因会在这次进程里被设置一次,读到的就是这次搜索本身的真实原因,不是别的进程/
// 别的时间点残留下来的陈旧值。
func lyricSourceFailureReasons(results []scoredLyricCandidateResult) map[string]string {
	reasons := lyricSourceFailureReasonsWith(results, sharedLyricSourceBreaker().transportFailureCodes(),
		lyricSourceEnabled, amllSkippedForMissingIDsNow())
	// 停着的源这一轮没发请求,原因就是额度用完,盖过传输层留下的旧记录。
	for source := range lyricSourceResumeAts(results, lyricSourceEnabled, time.Now()) {
		if reasons == nil {
			reasons = make(map[string]string)
		}
		reasons[source] = lyricTestReasonDailyQuotaExhausted
	}
	return reasons
}

// lyricSourceResumeAts:启用、这一轮没给出候选、且正停在每日额度里的源 -> 恢复时刻(unix 秒)。没有则 nil。
func lyricSourceResumeAts(results []scoredLyricCandidateResult, enabled func(string) bool, now time.Time) map[string]int64 {
	responded := lyricSourcesResponded(results)
	var out map[string]int64
	for _, source := range networkLyricSourceNames() {
		if containsString(responded, source) || !enabled(source) {
			continue
		}
		left, paused := sourceDayQuotaPausedFor(source, now)
		if !paused {
			continue
		}
		if out == nil {
			out = make(map[string]int64)
		}
		out[source] = now.Add(left).Unix()
	}
	return out
}

// lyricSourceFailureReasonsWith 是上面那个的可测版本:传输层代码表、启用判定、amll 缺 ID 标记
// 都从参数进,不碰包级状态(各源的 DiagnosedFailure 仍读进程级旁路 —— 那几条
// 各自有测试,这里只管合成规则)。
func lyricSourceFailureReasonsWith(results []scoredLyricCandidateResult, transport map[string]string,
	enabled func(string) bool, amllSkippedForMissingIDs bool) map[string]string {
	responded := lyricSourcesResponded(results)
	reasons := make(map[string]string)
	// 接了失败诊断的源(FailureDiagnoser)各自答专属原因;给过候选的不问。
	for _, source := range networkLyricSourceNames() {
		diagnoser, ok := lyricProviders().provider(source).(FailureDiagnoser)
		if !ok || containsString(responded, source) {
			continue
		}
		if r := diagnoser.DiagnosedFailure(); r != "" {
			reasons[source] = r
		}
	}
	// 传输层兜底(来龙去脉见 sourcebreaker.go 最后一节「传输层失败分类」):这一轮一个
	// HTTP 响应都没拿到的源,报 dns_failed / connect_failed / server_error。放在具体代码之后、
	// 只填空 —— 限流 / 地区限制 / 直连被堵比"连不上"更有信息量。只报启用的源:关掉的源这一轮
	// 不发请求(fetchScoredLyricCandidatesStreaming 直接跳过它们,见 enrich.go
	// lyricSourceSkipFor),表里即便有它的记录也是别的时候留下的,跟这一轮无关。
	for source, code := range transport {
		if containsString(responded, source) || !enabled(source) {
			continue
		}
		if _, has := reasons[source]; has {
			continue
		}
		reasons[source] = code
	}
	// amll 的派生归因(见 lyricsourcefailure.go 的 upstream_unreachable):它没有搜索接口,按曲目 ID 取词,
	// 按 ISRC / 歌名只在本地索引里找;索引不在手、ID 又都拿不到时一个请求都不发、传输层表里没有它。
	// 判据故意要求**网易云和 QQ 都**带传输层代码:只有一边死、另一边正常答了却没匹配上,
	// amll 缺 ID 是"上游没这首"的正常结果,不是连不上,那时如实留空("未给出候选")。
	// 网易云 / QQ 被用户关掉时它们不发请求、没有传输层记录 → 也不派生:那时 amll 缺 ID 是
	// 配置使然,不是网络(要不要在界面上单说这一点,归「未启用」那档管)。
	if amllSkippedForMissingIDs && enabled("amll") && !containsString(responded, "amll") {
		if _, has := reasons["amll"]; !has && transport["netease"] != "" && transport["qq"] != "" {
			reasons["amll"] = lyricFailureReasonUpstreamUnreachable
		}
	}
	if len(reasons) == 0 {
		return nil
	}
	return reasons
}
