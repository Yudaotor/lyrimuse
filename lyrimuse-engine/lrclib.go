package main

import (
	"cmp"
	"context"
	_ "image/jpeg" // 注册 JPEG 解码器
	_ "image/png"  // 网易云取色缩略图有时是 PNG(content-type 却谎报 jpg)
	"math"
	"math/rand/v2"
	"net/http"
	neturl "net/url"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

// lrclibResult.title/artist/album 是 LRCLIB 收录的这首歌的 trackName/artistName/
// albumName——纯粹给"搜索候选歌词"弹窗展示用,不参与任何匹配/打分逻辑,取自 /api/get
// 响应本身(本来就已经查到,只是原来只挑了 syncedLyrics 就把其余字段丢了)。LRCLIB 的
// API 没有封面图字段,这个来源永远给不出封面,不是没查、是压根不存在。纯音乐的结果同样带上命中的那一条。
//
// instrumental 是 LRCLIB 自己标注的"这首歌是纯音乐",一路传到 enrichEntry.Instrumental(见
// fetchScoredLyricCandidatesStreaming)。这个字段实际多是上传者交的空记录(批量上传工具对没找到词的曲目也发一条),
// 有人声的歌也有,所以 get 说纯音乐不算结论,照样往下搜(lrclibSearchPastInstrumental)。
type lrclibResult struct {
	lyrics, title, artist, album string
	// yrc / roma:条目 lyricsfile 里的逐字时间转成的 YRC、逐行罗马音(lrclibItemExtras),没有时为空。只跟带时间轴的
	// lyrics 一起出现;lyricsfile 带假名读音时 lyrics 前面还拼了一行 `[kana:…]`(attachKanaLine)。
	yrc, roma string
	// durationSecs:LRCLIB 自报的这首歌时长(秒),0=没给。透传用,见 lyricCandidate 同名字段。
	durationSecs float64
	instrumental bool
	// plainOnly:"只有纯文本歌词,没有带时间戳的版本"这个结论——LRCLIB 有时精确命中、
	// 内容和时长都对得上,但库里只有 plainLyrics、没有 syncedLyrics(常见于网易云/QQ
	// 搜索接口把标题里的敏感词过滤掉、返回空结果的歌,如海龟先生《Porn Star》)。这种
	// 情况不整个丢弃判定"没查到":纯文本也比什么都没有强(见"歌词窗口"的纯文本静态
	// 展示、"搜索候选歌词"弹窗的"无时间戳"标签)。
	// true 时 lyrics 装的是**纯文本**(没有 [mm:ss] 前缀),不是 isTimedLRC 判定链路能吃的
	// 东西——调用方(match.go 的 scoreLyricCandidateDetailed)看到这个标记要绕开"不是带
	// 时间戳的歌词就判废"那条闸,改判一个专门的、明确写着"仅纯文本"的理由,但**分数依旧
	// 钉死在 -1**——绝不能让它被 pickLyricCandidate/自动路径当成可用候选选中,只有"搜索
	// 候选歌词"弹窗里用户自己明确点选"采用此候选"才能用它。
	plainOnly bool
	// ownPlain:交出去的那份带时间轴、时长却不是本地这条录音的,而这条录音自己有一份纯文本(lrclibKeepOwnPlain)。
	ownPlain recordingPlainText
	// searched:带时间轴的这份是从 /api/search 的结果里挑的,同一份歌词带逐字的那条已经一起找过(lrclibWordTimedTwin)。
	searched bool
}

var (
	lrclibMu    sync.Mutex
	lrclibCache = newLyricResultCache[lrclibCached]() // lrclibCacheKey -> result
	// lrclibNoneCache:请求都问成了、查无此歌的结论(lrclibCacheKey -> 空结果),同 QQ 的 qqLyricNoneCache。
	lrclibNoneCache = newTTLCache[lrclibCached](lrclibNoneTTL, 1024)
)

// lrclibCached:缓存的结果、问的时候带的本地时长(命中条件见 sameAskedDuration)和繁体写法(lrclibForm,没问过是零值)。没拿到
// 带时间轴、时长对得上的,之后又有了没问过的繁体写法时只补问那一种(目录常比首轮晚回来),见 lrclibLyric。
type lrclibCached struct {
	r     lrclibResult
	asked float64
	form  lrclibForm
}

// lrclibForm:按繁体收录时要问的歌手和歌名(lrclibTraditionalForm);零值 = 没有要多问的写法。
type lrclibForm struct{ artist, title string }

// lrclibNoneTTL:查无的结论留多久。LRCLIB 是社区库,这段时间里刚好有人上传这一首的概率可以忽略。
const lrclibNoneTTL = 30 * time.Minute

// lrclibProvider 把 lrclibLyric 接到 LyricProvider 上。结果的源名由调度填(runLyricProvider)。
type lrclibProvider struct{ desc *ProviderDescriptor }

func (p lrclibProvider) Descriptor() *ProviderDescriptor { return p.desc }

// DiagnosedFailure / QueryIndependentFailure:最近一次请求被拒(lrclibRejectedStatus)时交 lrclib_rejected,之后任何一次请求
// 正常答了(含 404)就清掉。被拒跟检索词无关,补查轮换个写法照样被拒。
func (p lrclibProvider) DiagnosedFailure() string        { return lrclibLastFailureNow() }
func (p lrclibProvider) QueryIndependentFailure() string { return lrclibLastFailureNow() }

func (p lrclibProvider) Resolve(ctx context.Context, q ProviderQuery, _ RoundEnv) SourceResult {
	return lrclibLyric(ctx, q.Artist, q.SourceTitle, q.Album, q.DurationSecs).sourceResult()
}

func (r lrclibResult) sourceResult() SourceResult {
	return SourceResult{lyr: r.lyrics, yrc: r.yrc, roma: r.roma, matchTitle: r.title, matchArtist: r.artist, matchAlbum: r.album, srcDur: r.durationSecs, instrumental: r.instrumental, plainOnly: r.plainOnly, ownPlain: r.ownPlain}
}

// lrclibLyric 是网易云/QQ 音乐都没能给出逐行歌词时的第三档兜底。LRCLIB(lrclib.net)
// 是免费、无需 key 的开源逐行 LRC 歌词库，对网易云/QQ 音乐这类中文平台曲库覆盖偏弱的
// 欧美/R&B 等曲目往往有收录。"拿到时长对得上的逐行歌词"的结果照缓存;纯音乐、纯文本、时长对不上的兜底只在这次的请求
// 都问成了(没有 5xx / 429 / 拒绝 / 连不上)时才缓存;查无此歌在都问成了时进 lrclibNoneCache(lrclibNoneTTL)。
func lrclibLyric(ctx context.Context, artist, title, album string, durationSecs float64) lrclibResult {
	// 歌手空着不发请求:/api/get 的歌手是必填参数,空着必回 400;search 挑选要歌手对得上(lyricSourceArtistMatches 对空歌手
	// 一条都不认),只拿歌名搜也挑不出来。见 09 章决策 425。
	if title == "" || strings.TrimSpace(artist) == "" {
		return lrclibResult{}
	}
	key := lrclibCacheKey(artist, title, album, durationSecs)
	lrclibMu.Lock()
	known, ok := lrclibCache.get(key)
	lrclibMu.Unlock()
	ok = ok && sameAskedDuration(known.asked, durationSecs)
	if !ok {
		known, ok = lrclibNoneCache.get(key)
		ok = ok && sameAskedDuration(known.asked, durationSecs)
	}
	settled := func(r lrclibResult) bool { return lrclibResultRank(r, durationSecs) == lrclibRankSettled }
	if ok && settled(known.r) {
		return known.r
	}
	form := lrclibTraditionalForm(ctx, artist, title, album)
	if ok && (form == lrclibForm{} || form == known.form) {
		return known.r
	}

	ctx, sub := withLyricSubFetch(ctx)
	r := known.r
	if !ok {
		r = resolveLRCLIBLyricLocalForms(ctx, artist, title, album, durationSecs)
		// 本地写法问的这段时间里目录可能刚查到。
		if !settled(r) {
			form = lrclibTraditionalForm(ctx, artist, title, album)
		}
	}
	if !settled(r) && form != (lrclibForm{}) {
		if c := resolveLRCLIBForm(ctx, form, durationSecs); lrclibResultRank(c, durationSecs) > lrclibResultRank(r, durationSecs) {
			r = lrclibKeepOwnPlain(c, r, durationSecs)
		}
	}
	complete := sub.complete(ctx)
	switch {
	case r.lyrics != "" || r.instrumental:
		// 兜底结果是在有请求没问成时退下来的就不缓存:search 那一级被 503 打掉、只剩 get 的纯文本或纯音乐时,缓存下来之后的
		// 升级重试就再也不问 search 了。
		if settled(r) || complete {
			lrclibMu.Lock()
			lrclibCache.put(key, lrclibCached{r: r, asked: durationSecs, form: form})
			lrclibMu.Unlock()
		}
	case complete:
		lrclibNoneCache.put(key, lrclibCached{asked: durationSecs, form: form})
	}
	return r
}

// lrclibAnswered:这首刚问过 LRCLIB、而且问成了(有结论,含查无)。没问成(限流、连不上)的不进缓存。
func lrclibAnswered(artist, title, album string, durationSecs float64) bool {
	key := lrclibCacheKey(artist, title, album, durationSecs)
	lrclibMu.Lock()
	known, ok := lrclibCache.get(key)
	lrclibMu.Unlock()
	if !ok || !sameAskedDuration(known.asked, durationSecs) {
		known, ok = lrclibNoneCache.get(key)
	}
	return ok && sameAskedDuration(known.asked, durationSecs)
}

// lrclibCacheKey:artist|title|album 再加一位「本地时长知不知道」。不知道时 get 不带 duration,服务端交最早入库的那条,search
// 也只取第一个过门的;同一首之后带着时长再问要重新取,不能命中那一份。具体秒数不进键:同一首的时长读数有小抖动,进了键只会
// 反复穿透缓存;秒数记在缓存值里,差出抖动才重问(sameAskedDuration)。见 09 章决策 425。
func lrclibCacheKey(artist, title, album string, durationSecs float64) string {
	known := "0"
	if durationSecs > 0 {
		known = "1"
	}
	return artist + "|" + title + "|" + album + "|" + known
}

// lrclibTraditionalForm:本地标签是简体、LRCLIB 按繁体收录时,本地写法都没拿到带时间轴且时长对得上的之后要多问的那一种写法。
// LRCLIB 的歌手、歌名都按字形比,「孙燕姿 + 我懷念的」一条都搜不到,两栏要一起换。每一栏先用 Apple 目录里的繁体写法
// (catalogFormFor),没有时按字表猜(guessTraditionalArtist / guessTraditionalTitle)。
//
// 猜的只在首轮用:别名轮换的是歌手,歌名还是那一个,每个别名都按猜的写法再问一遍,一首歌就不止多 2 个请求;别名轮只用目录里记下的。
// 本地标签本来就有繁体字时(原样写法已经问过)、带假名或谚文时(日文汉字不是繁体中文)也不猜。跟本地或原样写法相同时没有要多问的。
// 见 09 章决策 520、522。
func lrclibTraditionalForm(ctx context.Context, artist, title, album string) lrclibForm {
	oa, ot, _, hasOriginal := searchQueryOriginalFrom(ctx)
	fa, ft := catalogFormFor(artist, title, album)
	guess := lyricQueryReasonFrom(ctx) == lyricQueryReasonPrimary &&
		!(hasOriginal && (toSimplified(oa) != oa || toSimplified(ot) != ot)) && !containsKana(artist+title+album) && !containsHangul(artist+title+album)
	if fa == "" && guess {
		fa = guessTraditionalArtist(artist)
	}
	if ft == "" && guess {
		ft = guessTraditionalTitle(title)
	}
	f := lrclibForm{artist: cmp.Or(fa, artist), title: cmp.Or(ft, title)}
	if f == (lrclibForm{artist, title}) || hasOriginal && f == (lrclibForm{oa, ot}) {
		return lrclibForm{}
	}
	return f
}

// lrclibFormSearchMax:按繁体写法问时 search 最多用几种歌名写法。
const lrclibFormSearchMax = 2

// resolveLRCLIBForm 按 f 那种写法问一遍,不带专辑,最多 2 个请求:歌名没有括号时 get 一次、没拿到再 search 一次
// (resolveLRCLIBLyric);带括号的 search 要按原样和去括号两种写法各搜一次(searchTitleVariants),就不再 get。
func resolveLRCLIBForm(ctx context.Context, f lrclibForm, durationSecs float64) lrclibResult {
	queries := searchTitleVariants(f.title)
	if len(queries) == 1 {
		return resolveLRCLIBLyric(ctx, f.artist, f.title, "", durationSecs)
	}
	items := lrclibSearchCandidatesBy(ctx, queries[:min(len(queries), lrclibFormSearchMax)], f.artist, f.title, "", durationSecs, 5*time.Second)
	return lrclibPickResult(items, f.artist, f.title, "", durationSecs)
}

// resolveLRCLIBLyricLocalForms:查询词被 searchQueryFields 改过写法(繁体转简体)时,先按原样写法(searchQueryOriginalFrom)
// 走完整三级,没拿到带时间轴、时长对得上的,再按归一后的写法查一遍(不带专辑的 get + search),两份取好的那份,
// 同样好时原样写法优先。LRCLIB 是各地用户上传的,繁体与日文汉字的歌按哪种写法收录的都有,只按简体查会漏,
// 见 09 章决策 137。
func resolveLRCLIBLyricLocalForms(ctx context.Context, artist, title, album string, durationSecs float64) lrclibResult {
	oa, ot, oal, ok := searchQueryOriginalFrom(ctx)
	if !ok {
		return resolveLRCLIBLyric(ctx, artist, title, album, durationSecs)
	}
	first := resolveLRCLIBLyric(ctx, oa, ot, oal, durationSecs)
	if lrclibResultRank(first, durationSecs) == lrclibRankSettled || (oa == artist && ot == title) {
		return first
	}
	second := resolveLRCLIBLyric(ctx, artist, title, "", durationSecs)
	if lrclibResultRank(second, durationSecs) > lrclibResultRank(first, durationSecs) {
		return lrclibKeepOwnPlain(second, first, durationSecs)
	}
	return lrclibKeepOwnPlain(first, second, durationSecs)
}

// lrclibResultRank 给 resolveLRCLIBLyric 的结果排个高低:带时间轴且时长对得上 > 纯音乐(search 里也没挑出同一版带时间轴的)
// > 带时间轴 > 纯文本 > 没有。
func lrclibResultRank(r lrclibResult, durationSecs float64) int {
	switch {
	case r.lyrics != "" && !r.plainOnly && sourceDurationFits(durationSecs, r.durationSecs):
		return lrclibRankSettled
	case r.instrumental:
		return 3
	case r.lyrics != "" && !r.plainOnly:
		return 2
	case r.lyrics != "":
		return 1
	}
	return 0
}

const lrclibRankSettled = 4

const lrclibHost = "lrclib.net"

// resolveLRCLIBLyric 三级降级,越往后越宽松,一级失败才试下一级(比"整源判没收录"更宽松)。
//
// 两级 get 都带 duration(lrclibDurationParam):服务端只认时长在 ±2 秒内的记录。不带时它按名字
// 取最早入库的那一条(ORDER BY id),常是旧的纯文本条目或别的版本,见 09 章决策 137。
//
// ① /api/get 带 album_name(原有行为,最严)
// ② /api/get 去掉 album_name —— album_name 是参与
//
//	匹配的,传一个 LRCLIB 那边没有的专辑名会直接 404,哪怕这首歌其实收录了。同一首
//	Michael Jackson - Blue Gangsta:album_name=XSCAPE → 200、=XSCAPE (Deluxe) → 200
//	(它库里恰好两条都有)、=一个瞎写的专辑名 → **404**、完全不传 → 200。而 Music.app
//	的专辑标签跟 LRCLIB 的写法经常对不上(本地化名、(Deluxe Edition) vs (Deluxe)、
//	大小写),所以这一级是纯赚:仍然是 artist+track 精确匹配,没有任何"挑候选"的风险。
//
// ③ /api/search 模糊检索 + 严格挑选 —— 覆盖曲名本身对不上的情况(Apple Music 标签常带
//
//	feat./remaster 后缀而 LRCLIB 是干净曲名)。这一级必须挑,而且**绝不能盲取第一条**:
//	实测搜 "Blue Gangsta (Original Version)" 返回的第一个候选 duration=4.0 秒,是明显的
//	垃圾数据。挑选规则见 pickLRCLIBSearchResult。
//
// 超时预算:8s + 5s + 5s = 最坏 18s,卡在 enrich 的 20s 搜索截止之内并留一点余量。
//
// 这个截止是**硬**的,不是软的:enrich.go 的 collect 循环 `case <-deadline: break collect`
// 之后就不再读 resultsCh、也不再调 onUpdate,晚到的结果整轮丢弃。所以三级串行的总预算必须
// 塞进 20s 里——超出去等于这一源白跑,前两级的收益也一起没了。(第一级从 10s 收到 8s 是为了
// 给后两级腾时间;lrclib.net 慢,但 8s 仍然远超它的正常响应。)
// 503 重试(lrclibRequest)与别的写法那几遍(resolveLRCLIBLyricLocalForms、resolveLRCLIBForm)不在这份预算里,同样受 20s 截止约束:
// 503 当场就回(约 0.6s),重试只多 1～2s;别的写法只在查询词被繁转简改过、或本地是简体时才查。
//
// get 层只在拿到**带时间轴、时长也对得上**(sourceDurationFits;本地或它自报的时长未知时不看)的版本时提前收工。
// 只有纯文本、或者时长明显不对的,先记下来当兜底、照常往下走:search 层可能有同名的
// 带时间轴版本,「带时间戳的一条都挑不出来,才轮到纯文本」(见 lrclibSearch)。search 层也没挑出带时间轴的,
// 再用这份兜底。get 说纯音乐的不问第二级 get(去掉专辑只会再拿到同一条或同名更早入库的那条),直接按 lrclibSearchPastInstrumental
// 去搜;挑不出同一版带时间轴的就交 get 那条纯音乐,不退给纯文本。见 09 章决策 425。
func resolveLRCLIBLyric(ctx context.Context, artist, title, album string, durationSecs float64) lrclibResult {
	var fallback, instrumental lrclibResult
	settled := func(r lrclibResult) bool {
		if r.lyrics != "" && !r.plainOnly && sourceDurationFits(durationSecs, r.durationSecs) {
			return true
		}
		if r.instrumental && !instrumental.instrumental {
			instrumental = r
		}
		if fallback.lyrics == "" && r.lyrics != "" {
			fallback = r
		}
		return false
	}
	if r := lrclibGet(ctx, artist, title, album, durationSecs, 8*time.Second); settled(r) {
		return r
	}
	if album != "" && !instrumental.instrumental {
		if r := lrclibGet(ctx, artist, title, "", durationSecs, 5*time.Second); settled(r) {
			return r
		}
	}
	if instrumental.instrumental {
		return lrclibSearchPastInstrumental(ctx, artist, title, album, durationSecs, instrumental, 5*time.Second)
	}
	s := lrclibSearch(ctx, artist, title, album, durationSecs, 5*time.Second)
	if s.instrumental || (s.lyrics != "" && !s.plainOnly) || fallback.lyrics == "" {
		return lrclibKeepOwnPlain(s, fallback, durationSecs)
	}
	return fallback
}

// lrclibKeepOwnPlain:r 带时间轴、自报时长却不是本地这条录音的,other(同一次查询里的另一份)有本录音的纯文本时,记在
// r.ownPlain 上:时间轴那份照旧交出去打分,都不能滚动显示时纯文本兜底用本录音这份(autoPlainTextFallback)。见 09 章决策 528。
func lrclibKeepOwnPlain(r, other lrclibResult, durationSecs float64) lrclibResult {
	if r.lyrics == "" || r.plainOnly || r.ownPlain.lyrics != "" || recordingLengthMatches(r.durationSecs, durationSecs) {
		return r
	}
	switch {
	case other.ownPlain.lyrics != "":
		r.ownPlain = other.ownPlain
	case other.plainOnly && other.lyrics != "" && recordingLengthMatches(other.durationSecs, durationSecs):
		r.ownPlain = recordingPlainText{lyrics: other.lyrics, title: other.title, artist: other.artist, album: other.album, durationSecs: other.durationSecs}
	}
	return r
}

// lrclibRequest 是三级共用的请求执行 + JSON 解码,out 传指针。
//
// 服务端同时只处理有限个请求,排不上队就回 503(ServerOverloaded + Retry-After: 1),不是在限我们的流:按
// Retry-After 等一下再发一次(lrclibOverloadWait),只重试这一次;429 带同样短的 Retry-After 时一样。第一次挂
// withLyricSourceRetryPending,一次过载应答加它的重试只算熔断的一次失败。见 09 章决策 137、272。
//
// 没问成(连不上、5xx、429、拒绝码 lrclibRejectedStatus、重试放弃)记一次 noteLyricSubFetchFailure;404(没收录)和别的 4xx
// (400 是参数不对)是问成了。拒绝码另记失败原因 lrclib_rejected,问成了的应答清掉它。
func lrclibRequest(ctx context.Context, url string, timeout time.Duration, out any) bool {
	for attempt := 0; ; attempt++ {
		reqCtx := ctx
		if attempt == 0 {
			reqCtx = withLyricSourceRetryPending(ctx)
		}
		req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, url, nil)
		if err != nil {
			return false
		}
		req.Header.Set("User-Agent", lrclibUserAgent())
		resp, err := doHTTPTracked(lyricHTTPClient(timeout), req)
		if err != nil {
			noteLyricSubFetchFailure(ctx)
			return false
		}
		if resp.StatusCode == http.StatusOK {
			ok := decodeLyricSourceJSON(req, resp, lyricSourceResponseMaxBytes, out) == nil
			resp.Body.Close()
			if !ok {
				noteLyricSubFetchFailure(ctx)
			} else {
				lrclibSetLastFailure("")
			}
			return ok
		}
		rejected := lrclibRejectedStatus(resp.StatusCode)
		failed := rejected || resp.StatusCode >= 500 || resp.StatusCode == http.StatusTooManyRequests
		switch {
		case rejected:
			lrclibSetLastFailure(lyricFailureReasonLRCLIBRejected)
		case !failed:
			lrclibSetLastFailure("")
		}
		wait, retry := lrclibOverloadWait(resp.StatusCode, resp.Header.Get("Retry-After"))
		resp.Body.Close()
		if retry && attempt == 0 {
			wait, retry = lrclibRetryWait(ctx, req.URL.Host, wait)
		}
		if !retry || attempt > 0 || !lrclibOverloadPause(ctx, wait) {
			if failed {
				noteLyricSubFetchFailure(ctx)
			}
			return false // 404(未收录)或其它错误放弃;下次 enrich 短 TTL 到期自然再试
		}
	}
}

// lrclibRejectedStatus:服务器拒绝回答的状态码(没授权、被挡、按法律或地区不给),跟 404 的「没收录」不是一回事。
func lrclibRejectedStatus(status int) bool {
	return status == http.StatusUnauthorized || status == http.StatusForbidden || status == http.StatusUnavailableForLegalReasons
}

var (
	lrclibLastFailureMu sync.Mutex
	lrclibLastFailure   string
)

func lrclibSetLastFailure(reason string) {
	lrclibLastFailureMu.Lock()
	lrclibLastFailure = reason
	lrclibLastFailureMu.Unlock()
}

func lrclibLastFailureNow() string {
	lrclibLastFailureMu.Lock()
	defer lrclibLastFailureMu.Unlock()
	return lrclibLastFailure
}

// lrclibUserAgent:LRCLIB 的使用规范要求带上能标识调用方的 User-Agent,链接指向项目现在的仓库。
func lrclibUserAgent() string {
	return clientName + "/" + clientVersion + " (+https://github.com/Yudaotor/lyrimuse)"
}

// lrclibRetryWait:重发前等多久。后台请求还要等本地的后台暂停结束(第一次 503 / 429 刚把它暂停了,见
// noteLyricSourceThrottled),不然重发那次在出站闸就被拦下、这一轮记成跳过;暂停还要超过 lyricSourceShortRetryMax
// 时不重发(ok = false)。要等的时间再加 lrclibRetryJitter 的随机抖动,只往后延:LRCLIB 的 API 文档要求重发前至少等满
// Retry-After,并加最多 30% 的随机抖动,免得同一时刻被限流的客户端一起重发。见 09 章决策 385。
func lrclibRetryWait(ctx context.Context, host string, wait time.Duration) (time.Duration, bool) {
	if outboundLaneOf(ctx) != laneBackground {
		return lrclibJittered(wait), true
	}
	g := sharedHostGuard()
	until, paused := g.backgroundPausedUntil(host)
	if !paused {
		return lrclibJittered(wait), true
	}
	left := until.Sub(g.now()) + 10*time.Millisecond
	if left > lyricSourceShortRetryMax {
		return 0, false
	}
	return lrclibJittered(max(wait, left)), true
}

// lrclibRetryJitterMax:重发等待上随机加的比例上限。
const lrclibRetryJitterMax = 0.3

// lrclibRetryJitter 给出 [0, lrclibRetryJitterMax) 里的一个随机比例。可换,只为单测;生产路径永远是这个实现。
var lrclibRetryJitter = func() float64 { return rand.Float64() * lrclibRetryJitterMax }

// lrclibJittered 把 d 按 lrclibRetryJitter 往后延;比例越界时夹回 [0, lrclibRetryJitterMax],结果不会短于 d。
func lrclibJittered(d time.Duration) time.Duration {
	f := min(max(lrclibRetryJitter(), 0), lrclibRetryJitterMax)
	return d + time.Duration(float64(d)*f)
}

// lrclibOverloadPause 等 d,ctx 先结束就返回 false。可换,只为单测;生产路径永远是这个实现。
var lrclibOverloadPause = func(ctx context.Context, d time.Duration) bool {
	select {
	case <-time.After(d):
		return true
	case <-ctx.Done():
		return false
	}
}

// lrclibOverloadWait:这次应答要不要等一下再发一次、等多久。只认 503 / 429 + 秒数写法、不超过 lyricSourceShortRetryMax
// 的 Retry-After。
func lrclibOverloadWait(status int, retryAfter string) (time.Duration, bool) {
	if status != http.StatusServiceUnavailable && status != http.StatusTooManyRequests {
		return 0, false
	}
	d, ok := retryAfterSeconds(retryAfter)
	if !ok || d > lyricSourceShortRetryMax {
		return 0, false
	}
	return d, true
}

// lrclibDurationParam:/api/get 的 duration 参数值。服务端只收 1～3600 秒(超出范围回 400),本地时长不在这个范围里就不带。
func lrclibDurationParam(durationSecs float64) string {
	if durationSecs < 1 || durationSecs > 3600 {
		return ""
	}
	return strconv.FormatFloat(durationSecs, 'f', 2, 64)
}

func lrclibGet(ctx context.Context, artist, title, album string, durationSecs float64, timeout time.Duration) lrclibResult {
	u := "https://lrclib.net/api/get?artist_name=" + neturl.QueryEscape(artist) +
		"&track_name=" + neturl.QueryEscape(title)
	if album != "" {
		u += "&album_name=" + neturl.QueryEscape(album)
	}
	if d := lrclibDurationParam(durationSecs); d != "" {
		u += "&duration=" + d
	}
	var out lrclibSearchItem
	if !lrclibRequest(ctx, u, timeout, &out) {
		return lrclibResult{}
	}
	if out.Instrumental {
		return lrclibResult{instrumental: true, durationSecs: out.Duration, title: out.TrackName, artist: out.ArtistName, album: out.AlbumName}
	}
	if isTimedLRC(out.SyncedLyrics) {
		ex := lrclibItemExtras(out)
		return lrclibResult{lyrics: attachKanaLine(out.SyncedLyrics, ex.kana), yrc: ex.yrc, roma: ex.roma, durationSecs: out.Duration, title: out.TrackName, artist: out.ArtistName, album: out.AlbumName}
	}
	// 没有带时间戳的版本——退而求其次看有没有纯文本(plainOnly 的头注)。仍然要求非空,
	// 空字符串谈不上"有份纯文本",跟"整个没查到"没区别。
	if out.PlainLyrics != "" {
		return lrclibResult{lyrics: out.PlainLyrics, plainOnly: true, durationSecs: out.Duration, title: out.TrackName, artist: out.ArtistName, album: out.AlbumName}
	}
	return lrclibResult{}
}

// lrclibSearchItem 同时用于 /api/get 的单条响应和 /api/search 的数组元素——两个端点
// 返回的字段集一致(实测核实过 /api/search 的元素含 trackName/artistName/albumName/
// duration/instrumental/plainLyrics/syncedLyrics)。
type lrclibSearchItem struct {
	TrackName    string  `json:"trackName"`
	ArtistName   string  `json:"artistName"`
	AlbumName    string  `json:"albumName"`
	Duration     float64 `json:"duration"`
	Instrumental bool    `json:"instrumental"`
	SyncedLyrics string  `json:"syncedLyrics"`
	// PlainLyrics:才读——见 lrclibResult.plainOnly 头注,只在没有 syncedLyrics
	// 时当兜底用,不参与任何"这条候选算不算数"的正常判定。
	PlainLyrics string `json:"plainLyrics"`
	// HasWordSync / Lyricsfile:服务端标的「有逐字」与整份 lyricsfile(YAML,见 lyricsfile.go),只用来取逐字、罗马音与假名标注。
	HasWordSync bool   `json:"hasWordSync"`
	Lyricsfile  string `json:"lyricsfile"`
}

// lrclibItemExtras 从条目的 lyricsfile 取逐字、罗马音、假名标注(lyricsfileExtrasFrom)。服务端标了 hasWordSync、
// 或者文档里出现 words / transliteration 才去解析。
func lrclibItemExtras(it lrclibSearchItem) lyricsfileExtras {
	if it.Lyricsfile == "" || (!it.HasWordSync && !strings.Contains(it.Lyricsfile, "words:") && !strings.Contains(it.Lyricsfile, "transliteration")) {
		return lyricsfileExtras{}
	}
	return lyricsfileExtrasFrom(it.Lyricsfile, it.SyncedLyrics)
}

// lrclibSearchItems 只取一次 /api/search 的候选数组,不做挑选。artist 为空时只按歌名搜。
func lrclibSearchItems(ctx context.Context, artist, title string, timeout time.Duration) []lrclibSearchItem {
	u := "https://lrclib.net/api/search?track_name=" + neturl.QueryEscape(title)
	if artist != "" {
		u += "&artist_name=" + neturl.QueryEscape(artist)
	}
	var items []lrclibSearchItem
	if !lrclibRequest(ctx, u, timeout, &items) {
		return nil
	}
	return items
}

func lrclibSearch(ctx context.Context, artist, title, album string, durationSecs float64, timeout time.Duration) lrclibResult {
	return lrclibPickResult(lrclibSearchCandidates(ctx, artist, title, album, durationSecs, timeout), artist, title, album, durationSecs)
}

// lrclibPickResult 从 search 的候选里挑一条交成结果。
func lrclibPickResult(items []lrclibSearchItem, artist, title, album string, durationSecs float64) lrclibResult {
	// 带时间戳的候选优先(allowPlainOnly=false,跟旧行为一致);一条都挑不出来才退一步
	// 认纯文本兜底——不是"两档一起扫、纯文本也能跟带时间戳的候选抢"，是"带时间戳的确实
	// 一条都没有,才轮到纯文本"(见 lrclibResult.plainOnly 头注)。
	best, plainOnly := pickLRCLIBSearchResultDetailed(items, artist, title, album, durationSecs, false)
	if best == nil {
		best, plainOnly = pickLRCLIBSearchResultDetailed(items, artist, title, album, durationSecs, true)
	}
	if best == nil {
		return lrclibResult{}
	}
	if plainOnly {
		return lrclibResult{lyrics: best.PlainLyrics, plainOnly: true, durationSecs: best.Duration, title: best.TrackName, artist: best.ArtistName, album: best.AlbumName}
	}
	r := lrclibTimedResult(*best)
	if !recordingLengthMatches(r.durationSecs, durationSecs) {
		if p, _ := pickLRCLIBSearchResultDetailed(lrclibUntimedItems(items), artist, title, album, durationSecs, true); p != nil {
			r = lrclibKeepOwnPlain(r, lrclibResult{lyrics: p.PlainLyrics, plainOnly: true, durationSecs: p.Duration, title: p.TrackName, artist: p.ArtistName, album: p.AlbumName}, durationSecs)
		}
	}
	return r
}

// lrclibUntimedItems:items 里没有带时间轴的正文、只有纯文本的那几条。
func lrclibUntimedItems(items []lrclibSearchItem) []lrclibSearchItem {
	return slices.DeleteFunc(slices.Clone(items), func(it lrclibSearchItem) bool { return isTimedLRC(it.SyncedLyrics) || it.PlainLyrics == "" })
}

// lrclibInstrumentalSameCutSecs:get 说纯音乐时,search 里带时间轴的条目自报时长跟本地时长、跟 get 那条的时长都得差在这么多秒
// 以内才采用。同 /api/get 的 duration 窗口(服务端只认 ±2 秒)。
const lrclibInstrumentalSameCutSecs = 2.0

// lrclibSearchPastInstrumental:get 说这首是纯音乐时照样去 search。LRCLIB 的 instrumental 多是上传者交的空记录,同一首带时间轴
// 的正版常在同一份 search 结果里;真纯音乐的同名带词条目常是别的剪辑版,所以只认自报时长跟本地、跟 get 那条都差在
// lrclibInstrumentalSameCutSecs 以内的(lrclibSameCut)。本地和 get 那条的时长都不知道时没法核对,不搜。挑不出就交 get 那条纯音乐。
// 见 09 章决策 425。
func lrclibSearchPastInstrumental(ctx context.Context, artist, title, album string, durationSecs float64, inst lrclibResult, timeout time.Duration) lrclibResult {
	anchor := durationSecs
	if anchor <= 0 {
		anchor = inst.durationSecs
	}
	if anchor <= 0 {
		return inst
	}
	var same []lrclibSearchItem
	for _, it := range lrclibSearchCandidates(ctx, artist, title, album, durationSecs, timeout) {
		if lrclibSameCut(it.Duration, durationSecs, inst.durationSecs) {
			same = append(same, it)
		}
	}
	best, _ := pickLRCLIBSearchResultDetailed(same, artist, title, album, anchor, false)
	if best == nil {
		return inst
	}
	return lrclibTimedResult(*best)
}

// lrclibSameCut:自报时长 d 跟本地时长 local、跟另一条的时长 other 都差在 lrclibInstrumentalSameCutSecs 以内;不知道的那一边不看,
// 两边都不知道、或 d 不知道时不算。
func lrclibSameCut(d, local, other float64) bool {
	if d <= 0 || (local <= 0 && other <= 0) {
		return false
	}
	return (local <= 0 || math.Abs(d-local) <= lrclibInstrumentalSameCutSecs) &&
		(other <= 0 || math.Abs(d-other) <= lrclibInstrumentalSameCutSecs)
}

// lrclibTimedResult:搜索结果里一条带时间轴的条目交成结果,逐字、罗马音、假名标注从它的 lyricsfile 取。
func lrclibTimedResult(it lrclibSearchItem) lrclibResult {
	ex := lrclibItemExtras(it)
	return lrclibResult{lyrics: attachKanaLine(it.SyncedLyrics, ex.kana), yrc: ex.yrc, roma: ex.roma, durationSecs: it.Duration, title: it.TrackName, artist: it.ArtistName, album: it.AlbumName, searched: true}
}

// lrclibSearchCandidates 按 searchTitleVariants 的几种写法并发搜,合并候选,不做挑选。
func lrclibSearchCandidates(ctx context.Context, artist, title, album string, durationSecs float64, timeout time.Duration) []lrclibSearchItem {
	// 原样标题和去括号裸标题各搜一次,**并发**跑,合并候选后由调用方统一挑一条。
	//
	// 为什么并发而不是再串一级降级:上面 resolveLRCLIBLyric 的三级已经吃掉 8+5+5=18s,
	// 而 enrich 那边 20s 是**硬**截止(到点就不再读 resultsCh,晚到的结果整轮丢弃,前两级
	// 的收益跟着一起没)。再串一级必然超预算。这两条查询打的是同一个端点、互不依赖,
	// 并发跑总耗时仍然只是一个 timeout,总预算一分钟没变。
	//
	// 为什么两条都要、不能只留裸标题:实测搜 "Automatic (Remastered 2014)" 回的两条
	// 都是同名重制版(严格档下唯一可能被接受的候选),搜 "Automatic" 回的 20 条则全是
	// 普通版。丢掉任何一条都会漏一类歌。
	return lrclibSearchCandidatesBy(ctx, searchTitleVariants(title), artist, title, album, durationSecs, timeout)
}

// lrclibSearchCandidatesBy 按 queries 的几种歌名写法并发搜,合并候选。title 是本地原样标题,只给取样钩子用。
func lrclibSearchCandidatesBy(ctx context.Context, queries []string, artist, title, album string, durationSecs float64, timeout time.Duration) []lrclibSearchItem {
	lists := make([][]lrclibSearchItem, len(queries))
	var wg sync.WaitGroup
	for i, q := range queries {
		wg.Add(1)
		go func(idx int, query string) {
			defer wg.Done()
			lists[idx] = lrclibSearchItems(ctx, artist, query, timeout)
		}(i, q)
	}
	wg.Wait()
	var items []lrclibSearchItem
	for _, l := range lists {
		items = append(items, l...)
	}
	// 挑选判定用的始终是**本地原样标题** title,裸标题只是搜索词——放宽的是"拿什么去搜",
	// 不是"什么算匹配"。合并顺序跟着 searchTitleVariants 走(忽略括号档裸标题在前、严格档
	// 原样在前),时长同样接近时排在前面的那一档优先(pick 的并列取先到者)。
	if lyricSearchItemsTap != nil {
		lyricSearchItemsTap("lrclib", artist, title, album, durationSecs, items)
	}
	return items
}

// 曲名判定统一走 match.go 的 lyricTitleAccepted。
//
// 历史:这一级曾经有一个专用的、比别处更严的 lrclibStrictTitleMatch —— 因为当时别的源
// 走的是 looseContains(双向子串包含),而这一级**只在前两级精确 get 都 404 之后才跑**,
// 恰好落在"这首歌 LRCLIB 大概没收录、search 返回的全是同歌手近似曲名"这个场合,双向包含
// 在那儿是灾难:查 "Real Love" 会命中 "Real Love Baby",时长又都在容差内,于是把另一首歌
// 的歌词当成这一首返回。lyricTitleAccepted 对**所有源**都收紧成了同一条
// 规则(相等 或 各自去括号后相等,不认子串),这个专用函数就没有存在的理由了。

// lrclibSearchDurationTolerance 跟 scoreLyricCandidate 的时长闸门(match.go 里那个
// ratio <= 0.25)取同一个值——挑一个下游注定会因为时长对不上而丢弃的候选毫无意义。
const lrclibSearchDurationTolerance = 0.25

// pickLRCLIBSearchResult 从 /api/search 的候选里挑一个,挑不出就返回 nil(宁可这一源没
// 结果,也不要把错的塞给下游)。纯函数,便于单测。
//
// 四道门,顺序无关但都必须过:
// ① 必须是真的带时间戳的逐行歌词(isTimedLRC)——search 的结果里 syncedLyrics 可能为空;
// ② 曲名要对得上,用的是**比 titleMatches 更严**的 lrclibStrictTitleMatch(理由见那边注释:
//
//	双向子串包含在这一级会把同歌手的近似曲名当成本曲);
//
// ③ 歌手要对得上(lyricSourceArtistMatches:artistMatches 的拆分比较 + 两侧多人
//
//	合credit 的段集交集档,仍比子串包含严,见 match.go 那边的防仿冒注释);
//
// ④ 版本限定词不能相反(versionTagsMismatch)——搜 "Song" 很容易返回 "Song (Live)",
//
//	那是另一次录音、时间轴对不上,见 match.go 里那段注释。
//
// 过门之后按时长挑最接近的。**这一步是必须的,不是优化**:实测搜
// "Blue Gangsta (Original Version)" 返回的第一个候选 duration=4.0 秒(库里的脏数据),
// 盲取第一条就会拿它。本地时长未知(durationSecs<=0)时退回"取第一个过门的",此时没有
// 任何信号能分辨,交给下游 scoreLyricCandidate 继续把关。
func pickLRCLIBSearchResult(items []lrclibSearchItem, artist, title, album string, durationSecs float64) *lrclibSearchItem {
	best, _ := pickLRCLIBSearchResultDetailed(items, artist, title, album, durationSecs, false)
	return best
}

// pickLRCLIBSearchResultDetailed 是 pickLRCLIBSearchResult 的完整版本——加
// allowPlainOnly 这道口子(见 lrclibResult.plainOnly 头注):false 时跟旧版逐字节一致
// (只认 isTimedLRC),true 时"没有带时间戳的版本"不再直接判废,退一步认"至少有纯文本"。
// 第二个返回值标出选中的这条究竟是不是靠纯文本兜底选出来的,调用方据此决定要不要给
// lrclibResult 打上 plainOnly 标记。
//
// allowPlainOnly 只放宽"要不要带时间戳"这一道门,其余判定(曲名/歌手/版本限定词/
// 时长容差)原样保留——纯文本候选跟带时间戳的候选面对的是同一套"这条到底是不是这首歌"
// 的身份核验,没有理由放松,松了就是在瞎猜。
//
// 时长最接近的那条没有逐字时,过了同样几道门的里面有带逐字的就改用它(lrclibWordTimedTwin)。
func pickLRCLIBSearchResultDetailed(items []lrclibSearchItem, artist, title, album string, durationSecs float64, allowPlainOnly bool) (best *lrclibSearchItem, plainOnly bool) {
	bestDiff := -1.0
	var passed []*lrclibSearchItem
	for i := range items {
		it := &items[i]
		timed := isTimedLRC(it.SyncedLyrics)
		if !timed && !(allowPlainOnly && it.PlainLyrics != "") {
			continue
		}
		if !lrclibItemIsSong(it, artist, title, album, durationSecs) {
			continue
		}
		if durationSecs <= 0 {
			if best == nil {
				best, plainOnly = it, !timed
			}
			continue
		}
		if it.Duration <= 0 {
			continue // 时长未知且我们有本地时长可比 → 没法核对,跳过(脏数据多出在这里)
		}
		diff := math.Abs(it.Duration-durationSecs) / durationSecs
		if diff > lrclibSearchDurationTolerance {
			continue
		}
		if bestDiff < 0 || diff < bestDiff {
			best, bestDiff, plainOnly = it, diff, !timed
		}
		if timed {
			passed = append(passed, it)
		}
	}
	if best != nil && !plainOnly {
		if w := lrclibWordTimedTwin(best, passed, durationSecs); w != nil {
			best = w
		}
	}
	return best, plainOnly
}

// lrclibItemIsSong:这条是不是要找的那首 —— 曲名、歌手对得上,版本限定词不相反。
//
// 专辑名一起看:限定词常常只写在专辑上(见 versionTagsMismatch 的注释)。
// v9 起带 sameRecordingDespiteVersionTags 豁免,与打分层的 versionTags 闸同一对
// 组合:本地专辑《My Space 演唱會紀念盤》(专辑名推导出 live)对上 lrclib 的截短
// 拼法 "My Space"(推导不出)会误判 mismatch,而这里有 it.Duration 可查,豁免的
// 四道门查得动——不加的话同场对版在召回层就被扔掉,连进打分的机会都没有。
func lrclibItemIsSong(it *lrclibSearchItem, artist, title, album string, durationSecs float64) bool {
	return lyricTitleAccepted(it.TrackName, title) && lyricSourceArtistMatches(it.ArtistName, artist) &&
		!versionTagsRejected(artist, title, album, durationSecs, it.ArtistName, it.TrackName, it.AlbumName, it.Duration)
}

// lrclibWordTimedTwin:best 自己没有逐字时,passed(过了身份、版本、时长各道门的带时间轴条目)里跟它是同一份歌词、又带逐字的那条;
// 有几条取时长最接近的,没有为 nil。它的自报时长跟本地要差在 lrclibInstrumentalSameCutSecs 以内(best 更近,不用另查),逐行的正文和
// 时间轴也要跟 best 对得上(classifyTimelines):同名同时长的条目里有音译、译文版和另一段剪辑,只看有没有逐字会把对的换成错的。
// 见 09 章决策 534。
func lrclibWordTimedTwin(best *lrclibSearchItem, passed []*lrclibSearchItem, durationSecs float64) *lrclibSearchItem {
	if durationSecs <= 0 || lrclibItemExtras(*best).yrc != "" {
		return nil
	}
	var twin *lrclibSearchItem
	var own []timelineLine
	for _, it := range passed {
		if it == best || !lrclibSameCut(it.Duration, durationSecs, 0) ||
			twin != nil && math.Abs(it.Duration-durationSecs) >= math.Abs(twin.Duration-durationSecs) {
			continue
		}
		yrc := lrclibItemExtras(*it).yrc
		if yrc == "" {
			continue
		}
		if own == nil {
			own = displayedTimeline(best.SyncedLyrics, "")
		}
		if classifyTimelines(displayedTimeline(it.SyncedLyrics, yrc), own, timelineOffsetPenaltyMs) == timelineAligned {
			twin = it
		}
	}
	return twin
}
