package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"math"
	"net/http"
	neturl "net/url"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

// 汽水音乐(Soda Music)歌词源 —— 全部源里第二个能给出**官方逐字**时间轴的(另一个是
// applemusic),也是唯一一个身份不靠搜索的。
//
// # 身份从哪来:本地队列缓存优先,搜索兜底
//
// `seo_track` 只认 track id、不吃歌名,所以这一路要先有 id。两条来源,顺序是固定的:
//
//  1. **汽水客户端自己的播放队列缓存**(sodaLocalTrackID,见 sodalocal.go)。那是客户端
//     为**正在播的这一条**写下的 id,零歧义、零请求,跟 amll 用 Apple/Spotify ID 直取是
//     同一条路子(见 platformtrackid.go 头注里"系统在播放时直接给的"那段)。用汽水听歌
//     时走的就是它,也正是同源加权(+250)成立的场景。
//  2. **搜索**(sodaSearch,见下面那一节)。本地拿不到时才用 —— 搜出来的是"名字对得上的
//     某一条",不保证是同一版录音,所以它是兜底而非等价替代。
//
// # 取词走 SEO 接口,无签名无 Cookie
//
// 歌词不落盘、只随 track_player 播放接口下发(见 sodalocal.go 头注),但 web 端给搜索引擎
// 用的 `seo_track` 端点按 track id 就能取到全文,**不需要签名、不需要 Cookie、不需要登录**。
// 响应里 `lyric.content` 是全文,`seo_track.track` 带曲名/歌手/专辑/时长(毫秒)。
//
// 这是给爬虫用的 SEO 端点,不是稳定契约:同一份客户端的 PC `track_v2` 接口已经下线过
// 一次。域名还带着 `beta-` 前缀。所以全程 fail-soft——取不到就当没有候选,不影响别的源。
// 两个主机都没问成、或应答不再是认得出的形状时,改取网页版的曲目分享页(sodaFetchSharePage):
// 同一份歌词和逐字时间轴嵌在页面里,只是没有译文。
//
// # 正文格式跟酷狗 KRC 逐字节同构
//
// `[行始ms,行长ms]<字内偏移ms,字长ms,0>字` —— 跟解密后的酷狗 KRC 正文**完全一样**,所以
// 归一化直接复用 krcToLRC / krcToYRC 两个现成函数(krcWordRegex 连尖括号都对得上),
// 不另写解析器。逐字数据因此天然是 YRCParser 语法,跟 netease/qq/kugou 同一口径。
// 少数曲目的 `lyric.type` 是 "lrc",正文是普通逐行 LRC、没有逐字,按逐行歌词收下。

const (
	// sodaSeoTrackPath 是 web 端的 SEO 曲目端点路径,主机按 sodaSeoHosts 的顺序试(sourcefallback.go)。
	// 见头注:SEO 端点不是稳定契约。
	sodaSeoTrackPath = "/luna/h5/seo_track"
	// sodaSeoTrackHost 单独列出来给熔断的主机映射用(sourcebreaker.go)。
	sodaSeoTrackHost = "beta-luna.douyin.com"
	// sodaSharePageURL:网页版曲目分享页,取词的最后一级备用(sodaFetchSharePage)。这个主机不进
	// 熔断映射:专辑预取也取它(sodaalbum.go),那边的故障不该停掉歌词源。
	sodaSharePageURL = "https://music.douyin.com/qishui/share/track"
	// sodaTrackPageParserName:parserdrift.go 里分享页取词这条路径的名字。
	sodaTrackPageParserName = "soda-track-share-page"
	// sodaImageBase / sodaImageTemplate:接口没带 url_cover.urls / template_prefix 时的兜底值。
	// 图片地址是「前缀 + uri + ~模板-处理参数.格式」,缺了 `~模板-...` 那段图片服务回 400。
	sodaImageBase     = "https://p3-luna.douyinpic.com/img/"
	sodaImageTemplate = "tplv-b829550vbb"
	// sodaCoverTransform:resize:0:0 取原图(实测 1500,跟 ~noop.image 同一张);填具体尺寸会按要求缩放,
	// 比原图大时是放大出来的。
	sodaCoverTransform = "resize:0:0.jpg"
	// sodaLyricTimeout 跟别的逐字源同量级。这一路只有一次请求、没有搜索轮。
	sodaLyricTimeout = 8 * time.Second
	// sodaUserAgent:SEO 端点按普通网页请求对待,给一个常见桌面 UA 即可,不伪装客户端。
	sodaUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
)

// sodaResult 跟别的源的同名结构同构。没有 plainOnly:汽水这一路要么给带计时的全文,
// 要么什么都没有 —— 实测未见过"只有纯文本"的形态,真出现时 krcToLRC 会因为没有计时行
// 返回空串,自然落到 empty()。
type sodaResult struct {
	lyrics, yrc, title, artist, album, cover string
	// tr:平台自带的中文译文(lyric.translations.cn,逐行 LRC,时间戳是原文的行首),没有时为空。
	tr string
	// durationSecs:汽水自报的曲长(秒),透传给打分的 sourceReportedDurationSecs。
	durationSecs float64
	// fromLocalClient:这条曲目的 id 取自汽水客户端的播放队列缓存(sodaLocalTrackID),
	// 不是搜索挑出来的。透传给 lyricCandidate.identityFromLocalClient,是同源加权的准入
	// 条件之一。 **不进 sodaCache** —— 那份缓存按 track id 存,同一个 id 两条路都可能
	// 取到;标记是"这一次怎么拿到的",由 sodaLyric 在缓存之外置位(值拷贝,不污染缓存)。
	fromLocalClient bool
	// noVocals:seo_track 说这条录音没有人声(sodaSeoTrackNoVocals),只在没给词时置位。是不是在放的这首由调用方
	// 按 fromLocalClient 判。汽水把没录词的有人声歌也标成没有人声,所以它只当最后一级兜底(instrumentalFromScored)。
	// 见 09 章决策 363、423。
	noVocals bool
	// unknown:seo_track 答了、汽水不认识这个曲目 id(只回非 0 的 status_code,没有曲目)。不是接口变了,也不是有曲无词。
	unknown bool
}

func (r sodaResult) empty() bool { return r.lyrics == "" && r.yrc == "" }

// sodaSeoTrackResponse 只摘用得上的字段。 歌词在**顶层** lyric.content;
// seo_track.lyric 实测恒为空,两处都留着是因为 music-lib 那边两处都读(接口两种形态都出现过)。
type sodaSeoTrackResponse struct {
	// StatusCode:曲库里没有这个 id 时应答只有非 0 的 status_code 和 status_info,没有 seo_track(1000091「SEO页面歌曲未知」)。
	StatusCode int `json:"status_code"`
	Lyric      struct {
		Content string `json:"content"`
		// Translations:语言代码 → 逐行 LRC,实测只见过 "cn"(外语歌才有)。
		Translations map[string]string `json:"translations"`
	} `json:"lyric"`
	SeoTrack struct {
		Track struct {
			ID       string `json:"id"`
			Name     string `json:"name"`
			Duration int64  `json:"duration"` // 毫秒
			// Vocal 为 2 是纯音乐(汽水界面据此显示「纯音乐」),FirstVocal 是人声起点,口径同 sodaLocalTrack。
			Vocal      int `json:"vocal"`
			FirstVocal *struct {
				Start int64 `json:"start"`
			} `json:"first_vocal"`
			// Preview:非会员试听段(毫秒),联想那条腿拼搜索候选用(sodaSearchItemFromSeo)。
			Preview struct {
				Start    int64 `json:"start"`
				Duration int64 `json:"duration"`
			} `json:"preview"`
			Artists []struct {
				Name string `json:"name"`
			} `json:"artists"`
			Album struct {
				Name     string `json:"name"`
				URLCover struct {
					URI            string   `json:"uri"`
					URLs           []string `json:"urls"`
					TemplatePrefix string   `json:"template_prefix"`
				} `json:"url_cover"`
			} `json:"album"`
		} `json:"track"`
		Lyric struct {
			Content string `json:"content"`
		} `json:"lyric"`
	} `json:"seo_track"`
}

var (
	sodaMu    sync.Mutex
	sodaCache = newLyricResultCache[sodaResult]()
	// sodaLyricNoneCache:sodaLyricByID 问成了、没给词的结论(有曲无词、不认这个 id),按曲目 id,sodaLyricNoneTTL 后作废:
	// 汽水会给曲目补词。
	sodaLyricNoneCache = newTTLCache[sodaResult](sodaLyricNoneTTL, 1024)

	sodaLastFailMu  sync.Mutex
	sodaLastFailure string

	// 搜索结果按"这一首歌的身份"缓存:同一首歌在别名轮/升级重试里会被问到好几次,
	// 没必要每次都重搜。存的是**原始**搜索结果,名次每次按这一次的时长现排(sodaRankCandidates 用时长过滤,
	// 第一次时长为 0 的话缓存下来的是没过时长那道的名次)。有有效期:搜过、一条都没有的只记 sodaSearchEmptyTTL,
	// 新上架的歌不用等进程重启才搜得到。
	sodaSearchMu    sync.Mutex
	sodaSearchCache = newSodaSearchCache()
)

// newSodaSearchCache:搜索结果最长留 sodaSearchTTL(空的那份由 sodaLyricFromHosts 按 sodaSearchEmptyTTL 另判),最多 sodaSearchCacheMax 条。
func newSodaSearchCache() *ttlCache[sodaSearchCacheEntry] {
	return newTTLCache[sodaSearchCacheEntry](sodaSearchTTL, sodaSearchCacheMax)
}

type sodaSearchCacheEntry struct {
	items []sodaSearchItem
	at    time.Time
	host  string // 答了话的那个主机
}

const (
	sodaSearchTTL      = 24 * time.Hour
	sodaSearchEmptyTTL = 30 * time.Minute
	sodaSearchCacheMax = 256
	sodaLyricNoneTTL   = 30 * time.Minute
)

func sodaSetLastFailureReason(reason string) {
	sodaLastFailMu.Lock()
	sodaLastFailure = reason
	sodaLastFailMu.Unlock()
}

// sodaLastFailureReasonNow 供 search-lyrics / test-lyric-sources 用。
//
// 只有一种会往这里记的模式:**响应不再是我们认识的形状**(soda_endpoint_changed)。
// 取词走的是给搜索引擎爬的 SEO 端点、不是稳定契约,同一客户端的 PC track_v2 已经整个
// 下线过一次(实测现在回 200 + 0 字节),所以"哪天它变了"要能被说出来,而不是退化成
// "这首歌没歌词"。反过来,"曲库里有这首歌但没词"和"这首没用汽水放过所以没有 id"都是
// **正常结果**,一个字都不往这里记 —— 报上去会让用户以为源坏了。
func sodaLastFailureReasonNow() string {
	sodaLastFailMu.Lock()
	defer sodaLastFailMu.Unlock()
	return sodaLastFailure
}

// sodaProvider 把 sodaLyric 接到 LyricProvider 上。结果的源名由调度填(runLyricProvider)。曲目 id 来自汽水客户端
// (播放队列缓存或预载缓存)时,seo_track 或队列缓存里的 vocal==2 记成这一条没有人声(sodalocal.go,09 章决策 363)。汽水把没录词的
// 有人声歌也标成 2,所以它不是播放器级的纯音乐信号,只在这一轮谁都没有能用的词时当兜底(09 章决策 423)。
type sodaProvider struct{ desc *ProviderDescriptor }

func (p sodaProvider) Descriptor() *ProviderDescriptor { return p.desc }

// DiagnosedFailure:只有「端点改了形状」这一种(soda_endpoint_changed)。没用汽水放过这首、拿不到曲目 id 时本来就不该有
// 候选,那是常态,不记失败。补查轮照问它:搜索那条路上别名会影响命中。
func (p sodaProvider) DiagnosedFailure() string { return sodaLastFailureReasonNow() }

// ProbeOwnTrack:共用的两首探测曲汽水一首只有翻唱、一首不在曲库。走搜索那条路(不看本地队列缓存),问的是联想 + seo_track
// (09 章决策 376)。
func (p sodaProvider) ProbeOwnTrack(ctx context.Context) bool {
	t := p.desc.Probe
	r, _ := sodaLyricBySearch(ctx, t.Artist, t.Title, "", 0)
	return !r.empty()
}

func (p sodaProvider) Resolve(ctx context.Context, q ProviderQuery, _ RoundEnv) SourceResult {
	r, noLyrics := sodaLyric(ctx, q.Artist, q.SourceTitle, q.Album, q.DurationSecs)
	noVocals := r.fromLocalClient && (r.noVocals || sodaLocalInstrumental(q.Artist, q.SourceTitle, q.Album, q.DurationSecs))
	return SourceResult{lyr: r.lyrics, yrc: r.yrc, tr: r.tr, matchTitle: r.title, matchArtist: r.artist, matchAlbum: r.album, matchCover: r.cover, srcDur: r.durationSecs, trackFoundNoLyrics: noLyrics, noVocals: noVocals, identityFromLocalClient: r.fromLocalClient}
}

// sodaLyric 取汽水歌词。拿不到本地曲目 id 就直接空手返回 —— 没装汽水 / 没用汽水放过
// 这首,本来就不该有它的候选,这时一个请求都不发。
// 第二个返回值是「汽水曲库里有这首歌、但平台没给词」——跟 netease/qq 那两路的同名结论
// 一个语义,由调用方填进 lyricSourceResult.trackFoundNoLyrics。
func sodaLyric(ctx context.Context, artist, title, album string, durationSecs float64) (sodaResult, bool) {
	if title == "" {
		return sodaResult{}, false
	}
	// 本地队列缓存优先:那是汽水客户端为**正在播的这一条**写下的 id,零歧义、零请求。
	// 拿不到才去搜索 —— 搜出来的是"名字对得上的某一条",不一定是同一版录音,所以它
	// 只是兜底,不是等价替代。
	if trackID := sodaLocalTrackID(artist, title, album, durationSecs); trackID != "" {
		r, noLyrics := sodaLyricByID(ctx, trackID, artist, title)
		if !r.unknown {
			// 在 sodaCache 之外置位:返回的是值拷贝,标记记的是"这一次的 id 哪来的",
			// 不是那份正文的属性。搜索路径拿到同一个 id 时不会继承它。
			r.fromLocalClient = true
			if r.noVocals {
				log.Printf("soda: %q - %q (id %s) is instrumental per seo_track", artist, title, trackID)
			}
			return r, noLyrics
		}
		// 本机缓存里的曲目汽水已经不认(下架、id 失效):按歌名搜。
		log.Printf("soda: %q - %q (local id %s) is unknown to seo_track; searching instead", artist, title, trackID)
	}
	return sodaLyricBySearch(ctx, artist, title, album, durationSecs)
}

// sodaLyricBySearch 搜索兜底:身份闸淘汰后按名次依次试,拿到带词的那条就收工。
// 这一轮允许问备用主机(lyricSearchAsksBackupHosts)时,答了话的主机给的结果里没有一条拿得到词,再问排在它后面的主机:
// 同一个查询两个主机给的结果可能整组不同,主用主机那份里连原版都没有。见 09 章决策 282。
func sodaLyricBySearch(ctx context.Context, artist, title, album string, durationSecs float64) (sodaResult, bool) {
	r, noLyrics, host := sodaLyricFromHosts(ctx, sodaSearchHosts, artist, title, album, durationSecs)
	if !r.empty() || host == "" || !lyricSearchAsksBackupHosts(ctx) {
		return r, noLyrics
	}
	i := slices.Index(sodaSearchHosts, host)
	if i < 0 || i+1 >= len(sodaSearchHosts) {
		return r, noLyrics
	}
	backup, backupNoLyrics, backupHost := sodaLyricFromHosts(ctx, sodaSearchHosts[i+1:], artist, title, album, durationSecs)
	if !backup.empty() {
		log.Printf("soda: %s had no usable match for %q - %q, backup host %s did", host, artist, title, backupHost)
		return backup, false
	}
	if !noLyrics && backupNoLyrics {
		return backup, true
	}
	return r, noLyrics
}

// sodaLyricFromHosts 按 hosts 的顺序搜一次(没问成才换下一个),过身份闸后按名次取词。host 是答了话的主机,
// 全都没问成时是空串。都没给词、有一条是有曲无词时,交回名次最前的那条有曲无词的曲目信息(歌名、歌手、专辑、时长)。
func sodaLyricFromHosts(ctx context.Context, hosts []string, artist, title, album string, durationSecs float64) (sodaResult, bool, string) {
	key := hosts[0] + "|" + artist + "|" + title
	now := time.Now()
	sodaSearchMu.Lock()
	cached, ok := sodaSearchCache.get(key)
	sodaSearchMu.Unlock()
	ttl := sodaSearchTTL
	if len(cached.items) == 0 {
		ttl = sodaSearchEmptyTTL
	}
	items, host := cached.items, cached.host
	if !ok || now.Sub(cached.at) >= ttl {
		var err error
		items, host, err = sodaSearchVia(ctx, hosts, artist, title)
		switch {
		case err != nil && len(items) == 0:
			// 本地熔断拦下的不逐条记:hostguard 跳闸时已经记过一条。
			if !errors.Is(err, errHostGuarded) {
				infoFailf("soda: search for %q - %q failed: %v", artist, title, err)
			}
			return sodaResult{}, false, ""
		case err != nil:
			// 联想那条腿有候选没问成:手上这几条照用,结果不完整,不缓存。
			noteLyricSubFetchFailure(ctx)
		default:
			sodaSearchMu.Lock()
			sodaSearchCache.put(key, sodaSearchCacheEntry{items: items, at: now.Round(0), host: host})
			sodaSearchMu.Unlock()
		}
	}
	ids := sodaRankCandidates(items, artist, title, album, durationSecs)
	// 一条都没通过身份闸 = 汽水没有这首歌(或只有对不上的版本),是正常结果,不报故障。
	var none sodaResult
	var noLyrics bool
	for i, id := range ids {
		if i >= sodaSearchMaxTries {
			break
		}
		r, found := sodaLyricByID(ctx, id, artist, title)
		if !r.empty() {
			return r, false, host
		}
		if found && !noLyrics {
			none, noLyrics = r, true
		}
	}
	return none, noLyrics, host
}

// sodaLyricByID 按曲目 id 取词。两条入口(本地 id / 搜索到的 id)共用。第二个返回值是「有这首、没词」;r.unknown 是汽水不认这个 id。
// 问成了、没给词的结论(有曲无词、不认这个 id)进 sodaLyricNoneCache,口径同 QQ 的 qqLyricNoneCache(09 章决策 419、423)。
func sodaLyricByID(ctx context.Context, trackID, artist, title string) (sodaResult, bool) {
	// 缓存键就是 track id:它已经是这条录音的完整身份。
	sodaMu.Lock()
	if v, ok := sodaCache.get(trackID); ok {
		sodaMu.Unlock()
		return v, false
	}
	if v, ok := sodaSuggestLyrics[trackID]; ok {
		delete(sodaSuggestLyrics, trackID)
		if !v.empty() {
			sodaCache.put(trackID, v)
		}
		sodaMu.Unlock()
		if v.empty() {
			sodaLyricNoneCache.put(trackID, v)
		}
		return v, v.empty() && !v.unknown
	}
	sodaMu.Unlock()
	if v, ok := sodaLyricNoneCache.get(trackID); ok {
		return v, !v.unknown
	}

	ctx, sub := withLyricSubFetch(ctx)
	r, noLyrics, broken, err := sodaFetchSeoTrack(ctx, trackID)
	if err != nil {
		// 传输层的失败(DNS / 连不上 / 5xx)由 sourcebreaker 按主机记,这里不重复登记 ——
		// 它们跟"端点改了形状"是两回事,混在一起会把一次网络抖动报成源失效。
		infoFailf("soda: seo_track for %q - %q (id %s) failed: %v", artist, title, trackID, err)
		return sodaResult{}, false
	}
	if broken {
		sodaSetLastFailureReason(lyricFailureReasonSodaEndpointChanged)
		log.Printf("soda: seo_track for %q - %q (id %s) answered without a track id — the endpoint shape changed", artist, title, trackID)
		return sodaResult{}, false
	}
	// 走到这里说明端点还认得出:把上一次可能记下的失效结论清掉,免得一次旧故障一直挂着。
	sodaSetLastFailureReason("")
	if r.empty() {
		if sub.complete(ctx) {
			sodaLyricNoneCache.put(trackID, r)
		}
		return r, noLyrics
	}
	if sub.complete(ctx) {
		sodaMu.Lock()
		sodaCache.put(trackID, r)
		sodaMu.Unlock()
	}
	return r, false
}

// sodaFetchSeoTrack 按 sodaSeoHosts 逐个主机问 seo_track 并归一化(响应体的解析见 sodaParseSeoTrack)。
// 都没问成(而且不是调用方取消)或应答认不出形状时改取曲目分享页,分享页也不行才把原来的结局交出去。
func sodaFetchSeoTrack(ctx context.Context, trackID string) (res sodaResult, trackFoundNoLyrics, broken bool, err error) {
	err = tryEach(ctx, sodaSeoHosts, func(host string) error {
		var e error
		res, trackFoundNoLyrics, broken, e = sodaFetchSeoTrackAt(ctx, host, trackID)
		return e
	})
	if (err == nil && !broken) || ctx.Err() != nil {
		return res, trackFoundNoLyrics, broken, err
	}
	if r, noLyrics, ok := sodaFetchSharePage(ctx, trackID); ok {
		// 分享页不带译文:这一份不进缓存,seo_track 好了之后再取一次带译文的(见 lyricsubfetch.go)。
		noteLyricSubFetchFailure(ctx)
		if broken {
			log.Printf("soda: seo_track for id %s answered without a track id; used the share page", trackID)
		} else {
			log.Printf("soda: seo_track for id %s failed (%v); used the share page", trackID, err)
		}
		return r, noLyrics, false, nil
	}
	return res, trackFoundNoLyrics, broken, err
}

// sodaFetchSharePage 取曲目分享页里嵌着的歌词。ok=false:页面没取到,或不是认得的形状。
func sodaFetchSharePage(ctx context.Context, trackID string) (res sodaResult, trackFoundNoLyrics, ok bool) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, sodaSharePageURL+"?track_id="+neturl.QueryEscape(trackID), nil)
	if err != nil {
		return sodaResult{}, false, false
	}
	req.Header.Set("User-Agent", sodaUserAgent)
	resp, err := doHTTPTracked(lyricHTTPClient(sodaLyricTimeout), req)
	if err != nil {
		return sodaResult{}, false, false
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return sodaResult{}, false, false
	}
	page, err := io.ReadAll(io.LimitReader(resp.Body, lyricSourceResponseMaxBytes))
	if err != nil {
		return sodaResult{}, false, false
	}
	body, found := sodaParseSharePage(page, trackID)
	if !found {
		noteParserUnrecognized(sodaTrackPageParserName, "_ROUTER_DATA loaderData.track_page.audioWithLyricsOption missing or track id differs")
		return sodaResult{}, false, false
	}
	noteParserRecognized(sodaTrackPageParserName)
	r, noLyrics, _ := sodaParseSeoTrack(body)
	return r, noLyrics, true
}

// sodaParseSharePage 把分享页 `_ROUTER_DATA = {…}` 里的曲目与歌词换成 seo_track 的应答形状,归一化
// 交给 sodaParseSeoTrack。页面上的曲目 id 必须等于要的那个,否则不认。纯函数,单测直接喂页面。
//
// 歌词每句有两种形状:带逐字 words 的(lyricType krc),拼回 KRC 正文;只有 start(秒)的(lyricType
// lrc),拼成逐行 LRC。页面在正文前插了 songMakerTeamSentences 那几句作词作曲,seo_track 的正文里没有,
// 跳过。页面上第一句的起点恒为 0、最后一句的终点是个极大的占位值,所以 KRC 那种的行起止取首字的起点、
// 末字的终点(跟 seo_track 正文一致);逐行那种没有字可取,首句起点只能是 0。
func sodaParseSharePage(page []byte, trackID string) (sodaSeoTrackResponse, bool) {
	marker := []byte("_ROUTER_DATA = ")
	i := bytes.Index(page, marker)
	if i < 0 {
		return sodaSeoTrackResponse{}, false
	}
	var data struct {
		LoaderData struct {
			TrackPage struct {
				Option struct {
					// trackInfo 跟 seo_track.track 同一个结构,直接解进 sodaSeoTrackResponse。
					TrackInfo json.RawMessage `json:"trackInfo"`
					Credits   []string        `json:"songMakerTeamSentences"`
					Lyrics    struct {
						Sentences []struct {
							Start *float64 `json:"start"` // 秒
							Text  string   `json:"text"`
							Words []struct {
								StartMs int64  `json:"startMs"`
								EndMs   int64  `json:"endMs"`
								Text    string `json:"text"`
							} `json:"words"`
						} `json:"sentences"`
					} `json:"lyrics"`
				} `json:"audioWithLyricsOption"`
			} `json:"track_page"`
		} `json:"loaderData"`
	}
	// 只解第一个 JSON 值,后面紧跟着的是页面脚本。
	if err := json.NewDecoder(bytes.NewReader(page[i+len(marker):])).Decode(&data); err != nil {
		return sodaSeoTrackResponse{}, false
	}
	opt := data.LoaderData.TrackPage.Option
	var body sodaSeoTrackResponse
	if len(opt.TrackInfo) == 0 || json.Unmarshal(opt.TrackInfo, &body.SeoTrack.Track) != nil || body.SeoTrack.Track.ID != trackID {
		return sodaSeoTrackResponse{}, false
	}
	credits := make(map[string]bool, len(opt.Credits))
	for _, c := range opt.Credits {
		credits[strings.TrimSpace(c)] = true
	}
	oneLine := strings.NewReplacer("\r", "", "\n", "")
	var lines []string
	for _, s := range opt.Lyrics.Sentences {
		text := strings.TrimSpace(s.Text)
		if credits[text] {
			continue
		}
		if n := len(s.Words); n > 0 {
			start := s.Words[0].StartMs
			var b strings.Builder
			fmt.Fprintf(&b, "[%d,%d]", start, max(s.Words[n-1].EndMs-start, 0))
			for _, w := range s.Words {
				fmt.Fprintf(&b, "<%d,%d,0>%s", max(w.StartMs-start, 0), max(w.EndMs-w.StartMs, 0), oneLine.Replace(w.Text))
			}
			lines = append(lines, b.String())
			continue
		}
		if s.Start != nil && text != "" {
			lines = append(lines, lrcTimestamp(int(math.Round(*s.Start*1000)))+oneLine.Replace(text))
		}
	}
	body.Lyric.Content = strings.Join(lines, "\n")
	return body, true
}

// sodaFetchSeoTrackAt 打一个主机上的 seo_track;两个主机同一个路径、同一个响应结构(实测)。
func sodaFetchSeoTrackAt(ctx context.Context, host, trackID string) (res sodaResult, trackFoundNoLyrics, broken bool, err error) {
	raw, err := sodaGetSeoTrackAt(ctx, host, trackID)
	if err != nil {
		return sodaResult{}, false, false, err
	}
	var body sodaSeoTrackResponse
	if err := json.NewDecoder(bytes.NewReader(raw)).Decode(&body); err != nil {
		return sodaResult{}, false, false, err
	}
	r, noLyrics, broken := sodaParseSeoTrack(body)
	return r, noLyrics, broken, nil
}

// sodaGetSeoTrackAt 取一个主机上 seo_track 的应答体;取歌词(sodaFetchSeoTrackAt)和问曲目信息(sodatrackmeta.go)共用。
// 200 但应答体不是 JSON(风控页之类)按这个接口被拒记一次(reportEndpointRejected):查无此曲照样回 JSON。
func sodaGetSeoTrackAt(ctx context.Context, host, trackID string) ([]byte, error) {
	params := neturl.Values{}
	params.Set("track_id", trackID)
	params.Set("device_platform", "web")
	u := "https://" + host + sodaSeoTrackPath + "?" + params.Encode()

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", sodaUserAgent)
	resp, err := doHTTPTracked(lyricHTTPClient(sodaLyricTimeout), req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("status %d", resp.StatusCode)
	}
	raw, err := io.ReadAll(io.LimitReader(resp.Body, lyricSourceResponseMaxBytes))
	if err != nil {
		return nil, err
	}
	if !json.Valid(raw) {
		reportEndpointRejected(req.URL)
		return nil, errors.New("answered 200 without JSON")
	}
	reportEndpointAccepted(req.URL)
	return raw, nil
}

// sodaParseSeoTrack 把响应归一化成候选,并分出这一路的**三种结局**。纯函数,单测直接喂结构体。
//
// 正文取**顶层** lyric.content 优先、seo_track.lyric.content 兜底,理由见那个结构体的注释。
//
// 三种结局必须分开,否则端点变化会伪装成"这首歌没歌词"静默退化(这是 SEO 端点最可能的
// 失效形态:改了结构照样回 200,JSON 解得动、字段缺失变零值):
//
//   - broken —— 连 `seo_track.track.id` 都没有,也不是「不认这个 id」的应答。响应不是我们认识的那个形状了,归
//     soda_endpoint_changed,两处诊断面据此报"这个源坏了",不是"这首歌没词"。
//   - res.unknown —— 没有曲目、带非 0 的 status_code:汽水不认这个 id(下架、id 失效),是正常结果,不报故障。
//   - trackFoundNoLyrics —— 有 id、没正文(或正文没有一行计时)。曲库里有这首歌、平台
//     没给词,是**正常结果**,跟 netease/qq 那两路的同名结论一个语义,不报故障。结果带这条曲目的歌名、歌手、专辑、时长。
//   - 正常候选。
func sodaParseSeoTrack(body sodaSeoTrackResponse) (res sodaResult, trackFoundNoLyrics, broken bool) {
	if strings.TrimSpace(body.SeoTrack.Track.ID) == "" {
		if body.StatusCode != 0 {
			return sodaResult{unknown: true}, false, false
		}
		return sodaResult{}, false, true
	}
	t := body.SeoTrack.Track
	names := make([]string, 0, len(t.Artists))
	for _, a := range t.Artists {
		if n := strings.TrimSpace(a.Name); n != "" {
			names = append(names, n)
		}
	}
	info := sodaResult{
		title:        dashTailAsBracket(t.Name),
		artist:       strings.Join(names, "/"),
		album:        strings.TrimSpace(t.Album.Name),
		durationSecs: float64(t.Duration) / 1000,
	}
	noLyrics := info
	noLyrics.noVocals = sodaSeoTrackNoVocals(body)
	content := body.Lyric.Content
	if strings.TrimSpace(content) == "" {
		content = body.SeoTrack.Lyric.Content
	}
	if strings.TrimSpace(content) == "" {
		return noLyrics, true, false
	}
	// 跟酷狗 KRC 正文同构,两个现成函数直接用,见头注。
	lrc, yrc := krcToLRC(content), krcToYRC(content)
	if lrc == "" && isTimedLRC(content) {
		// 普通逐行 LRC(lyric.type 为 "lrc"),没有逐字。
		lrc, yrc = strings.TrimSpace(content), ""
	}
	if lrc == "" {
		// 没有计时行 = 拿到的是个没法用的壳,口径同 krcToLRC 里那条守卫。曲目本身是在的,
		// 所以归"有这首歌、没有可用歌词",不是端点坏了。
		return noLyrics, true, false
	}
	tr := strings.TrimSpace(body.Lyric.Translations["cn"])
	if !isTimedLRC(tr) {
		tr = ""
	}
	res = info
	res.lyrics, res.yrc, res.tr = lrc, yrc, tr
	res.cover = sodaCoverURL(t.Album.URLCover.URI, t.Album.URLCover.URLs, t.Album.URLCover.TemplatePrefix)
	return res, false, false
}

// sodaSeoTrackNoVocals:seo_track 那条曲目标成纯音乐,判据同 sodaLocalInstrumental(vocal==2,带人声起点的不信)。
func sodaSeoTrackNoVocals(body sodaSeoTrackResponse) bool {
	t := body.SeoTrack.Track
	return t.Vocal == sodaLocalVocalInstrumental && (t.FirstVocal == nil || t.FirstVocal.Start <= 0)
}

// sodaCoverURL 把 album.url_cover 的 uri / urls / template_prefix 拼成可取的图片地址。
// 空 uri 给空串(调用方的 coverOrFallback 会接手)。
func sodaCoverURL(uri string, bases []string, template string) string {
	uri = strings.TrimSpace(uri)
	if uri == "" {
		return ""
	}
	base := sodaImageBase
	for _, b := range bases {
		if b = strings.TrimSpace(b); strings.HasPrefix(b, "https://") {
			base = b
			break
		}
	}
	if !strings.HasSuffix(base, "/") {
		base += "/"
	}
	if template = strings.TrimSpace(template); template == "" {
		template = sodaImageTemplate
	}
	return base + uri + "~" + template + "-" + sodaCoverTransform
}

// ---- 搜索:本地拿不到曲目 id 时的兜底 ----
//
// 本地队列缓存只有"用汽水放过的歌"(见文件头注),而 `seo_track` 只认 track id、不吃歌名。
// 所以用别的播放器听歌时,这一路要先把歌名搜成 id。
//
// 整页搜索不给曲目时(网关对不带签名的请求整体回 200 + 空应答体、被本地熔断拦下、没问成或真的没有),改问搜索联想
// (sodasuggest.go)。整页搜索回来认不出的应答按接口被拒记进 hostguard 的接口熔断,连着被拒就停一阵、到期放一次试探,
// 恢复了自动用回来;同时记进解析漂移,健康检查的「汽水搜索」一行据此报出来。见 09 章决策 375。
//
// 搜索**不需要伪装成客户端**:实测 `q` / `cursor` / `count` / `aid` 四个参数就够,
// 普通桌面 UA、甚至完全不带 UA 都照样 200。music-lib 那份实现里带着几十个 Android 设备
// 参数(含固定的 device_id / iid / cdid),那是别人某台真机的标识 —— 照抄只会平添被识别
// 的风险,这里一个都不带。
//
// 排序不能直接信:实测搜"方大同 Sorry",第 2 条是 Live 版、第 5 条是 Justin Bieber
// 的同名歌。所以跟酷我那套一样**自己重新打分**,身份闸用跟别的源完全一致的判定函数
// (lyricTitleAccepted / lyricSourceArtistMatches / versionTagsMismatch,歌手对不上时加酷狗
// 那条三角验证并收紧一道,见 lyricRecordingTriangleMatchesGuarded),不为这一个源另起一套更松的规则;只把
// 汽水自己的歌名写法先归一(dashTailAsBracket,同酷我的 kuwoSongTitle)。
const (
	// sodaSearchPath:搜索端点的路径,主机按 sodaSearchHosts 的顺序试(sourcefallback.go)。
	sodaSearchPath = "/luna/search/track"
	// sodaSearchHost 给熔断的主机映射用(sourcebreaker.go)。
	sodaSearchHost = "api.qishui.com"
	// sodaSearchAID:汽水 web 端的固定应用号,跟设备无关。
	sodaSearchAID = "386088"
	// sodaSearchCount:一次要多少条。身份闸会淘汰大半,20 条足够覆盖"原版排在几条之后"。
	sodaSearchCount = 20
	// sodaSearchParserName:parserdrift.go 里整页搜索这条路径的名字;sodaSearchHealthItem 也读它。
	sodaSearchParserName = "soda-search"
	// sodaSearchMaxTries:通过身份闸后最多按名次试几条。取词那一步响应不小(实测 ~250KB),
	// 不像酷我那样并发拉 5 条;绝大多数情况第一条就有词,试到第三条还没有就认了。
	sodaSearchMaxTries = 3
)

// sodaSearchItem 只摘身份闸与打分用得上的字段。
type sodaSearchItem struct {
	ID       string
	Name     string
	Artist   string
	Album    string
	Duration float64 // 秒
	// 非会员试听段(毫秒),没有就是 0。见 sodapreview.go。
	PreviewStartMs    int64
	PreviewDurationMs int64
	// NoVocals:seo_track 把这条标成没有人声(sodaSeoTrackNoVocals,联想那条腿才有)。只用来排序和收紧时长闸
	// (sodaCandidateScore、sodaRankCandidates),不产生纯音乐结论(09 章决策 141)。
	NoVocals bool
}

// sodaSearchResponse 只摘曲目列表。结构是 result_groups[].data[].entity.track。
type sodaSearchResponse struct {
	ResultGroups []struct {
		ID   string `json:"id"`
		Data []struct {
			Entity struct {
				Track struct {
					ID       string `json:"id"`
					Name     string `json:"name"`
					Duration int64  `json:"duration"` // 毫秒
					Artists  []struct {
						Name string `json:"name"`
					} `json:"artists"`
					Album struct {
						Name string `json:"name"`
					} `json:"album"`
					Preview struct {
						Start    int64 `json:"start"`
						Duration int64 `json:"duration"`
					} `json:"preview"`
				} `json:"track"`
			} `json:"entity"`
		} `json:"data"`
	} `json:"result_groups"`
}

// sodaParseSearch 把响应摊成候选列表。纯函数,单测直接喂结构体。
func sodaParseSearch(body sodaSearchResponse) []sodaSearchItem {
	var out []sodaSearchItem
	for _, g := range body.ResultGroups {
		// 只认曲目那一组:同一个响应里还会回歌手/专辑/歌单等别的组。
		if g.ID != "tracks" {
			continue
		}
		for _, d := range g.Data {
			t := d.Entity.Track
			if strings.TrimSpace(t.ID) == "" {
				continue
			}
			names := make([]string, 0, len(t.Artists))
			for _, a := range t.Artists {
				if n := strings.TrimSpace(a.Name); n != "" {
					names = append(names, n)
				}
			}
			out = append(out, sodaSearchItem{
				ID:       strings.TrimSpace(t.ID),
				Name:     dashTailAsBracket(t.Name),
				Artist:   strings.Join(names, "/"),
				Album:    strings.TrimSpace(t.Album.Name),
				Duration: float64(t.Duration) / 1000,

				PreviewStartMs:    t.Preview.Start,
				PreviewDurationMs: t.Preview.Duration,
			})
		}
	}
	return out
}

// sodaCandidateScore 给一条搜索结果打分:分数越高越像本地这首歌,负数 = 淘汰。
// 判据与取值口径同 kuwoCandidateScore,见那边的注释。纯函数,便于单测。
//
// 歌手对不上时还有第二条依据 lyricRecordingTriangleMatchesGuarded。这样收下的从 0 分起算,排在歌手对得上的后面。
//
// 标成没有人声的(sodaNoVocalsElsewhere)两边时长都知道时,要差在 1% 以内才收:汽水没录词的有人声歌是同一条录音、时长
// 一致;歌名不带标记的纯音乐改编版(钢琴版、器乐专辑里的同名曲)长度不同,别把它认成本地这首。见 09 章决策 423。
func sodaCandidateScore(item sodaSearchItem, artist, title, album string, durationSecs float64) int {
	if !lyricTitleAccepted(item.Name, title) {
		return -1
	}
	score := 100
	if !lyricSourceArtistMatches(item.Artist, artist) {
		if !lyricRecordingTriangleMatchesGuarded(item.Name, item.Album, item.Artist, item.Duration, title, album, artist, durationSecs) {
			return -1
		}
		score = 0
	}
	if versionTagsRejected(artist, title, album, durationSecs, item.Artist, item.Name, item.Album, item.Duration) {
		return -1
	}
	if sodaNoVocalsElsewhere(item, title, album) && durationSecs > 0 && item.Duration > 0 &&
		!durationsWithin(item.Duration, durationSecs, lyricRecordingTriangleDurationTolerance) {
		return -1
	}
	if durationSecs > 0 {
		if item.Duration <= 0 {
			return score // 时长未知,不额外加分也不扣分
		}
		// 时长闸同本机队列、曲库那几条路(sourceDurationFits)。见 09 章决策 448。
		if !sourceDurationFits(durationSecs, item.Duration) {
			return -1
		}
		score += int((1 - math.Abs(item.Duration-durationSecs)/durationSecs) * 50)
	}
	return score
}

// sodaSearch 按 sodaSearchHosts 逐个主机发一次搜索请求;只有没问成才换下一个。err 非空时 items 可能还带着部分结果,
// 见 sodaSearchVia。
func sodaSearch(ctx context.Context, artist, title string) ([]sodaSearchItem, error) {
	items, _, err := sodaSearchVia(ctx, sodaSearchHosts, artist, title)
	return items, err
}

// sodaSearchVia 同 sodaSearch,主机按 hosts 的顺序试;另外交出答了话的那个主机。整页搜索没给出曲目时改问联想
// (sodaSearchBySuggest):err 非空、items 不空是联想那条腿的部分结果,能用、别缓存。
func sodaSearchVia(ctx context.Context, hosts []string, artist, title string) ([]sodaSearchItem, string, error) {
	// 搜索词里歌名带编号时去掉带编号的那几层,见 lyricQueryTitle。
	q := strings.TrimSpace(strings.TrimSpace(artist) + " " + strings.TrimSpace(lyricQueryTitle(title)))
	if q == "" {
		return nil, "", nil
	}
	var items []sodaSearchItem
	var answered string
	err := tryEach(ctx, hosts, func(host string) error {
		got, err := sodaSearchAt(ctx, host, q)
		if err == nil {
			items, answered = got, host
		}
		return err
	})
	if len(items) > 0 || ctx.Err() != nil {
		return items, answered, err
	}
	sugItems, sugHost, sugErr := sodaSearchBySuggest(ctx, hosts, artist, title)
	if sugErr == nil || len(sugItems) > 0 {
		return sugItems, sugHost, sugErr
	}
	if err == nil {
		// 整页搜索答了没有、联想没问成:按整页搜索的「没有」算。
		return nil, answered, nil
	}
	return nil, "", sugErr
}

// sodaSearchAt 打一个主机上的搜索;两个主机同一个路径、同一个响应结构(实测)。
func sodaSearchAt(ctx context.Context, host, q string) ([]sodaSearchItem, error) {
	params := neturl.Values{}
	params.Set("q", q)
	params.Set("cursor", "0")
	params.Set("count", strconv.Itoa(sodaSearchCount))
	params.Set("aid", sodaSearchAID)

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, "https://"+host+sodaSearchPath+"?"+params.Encode(), nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", sodaUserAgent)
	resp, err := doHTTPTracked(lyricHTTPClient(sodaLyricTimeout), req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("status %d", resp.StatusCode)
	}
	raw, err := io.ReadAll(io.LimitReader(resp.Body, lyricSourceResponseMaxBytes))
	if err != nil {
		return nil, err
	}
	body, ok := sodaDecodeSearch(raw)
	if !ok {
		reportEndpointRejected(req.URL)
		noteParserUnrecognized(sodaSearchParserName, sodaRefusalDetail(raw, "result_groups"))
		return nil, errSodaSearchRefused
	}
	reportEndpointAccepted(req.URL)
	noteParserRecognized(sodaSearchParserName)
	return sodaParseSearch(body), nil
}

// sodaDecodeSearch 解整页搜索的应答;ok=false 是认不出的形状:空应答体、不是 JSON、没有 result_groups 字段
// (result_groups 为空数组是「没搜到」)。纯函数。
func sodaDecodeSearch(raw []byte) (sodaSearchResponse, bool) {
	var probe struct {
		ResultGroups json.RawMessage `json:"result_groups"`
	}
	if json.Unmarshal(raw, &probe) != nil || len(probe.ResultGroups) == 0 || string(probe.ResultGroups) == "null" {
		return sodaSearchResponse{}, false
	}
	var body sodaSearchResponse
	if json.Unmarshal(raw, &body) != nil {
		return sodaSearchResponse{}, false
	}
	return body, true
}

// sodaNoVocalsElsewhere:候选标成没有人声,本地这首却不是纯音乐版(歌名、专辑里没有伴奏 / 纯音乐这类标记)。
func sodaNoVocalsElsewhere(item sodaSearchItem, title, album string) bool {
	return item.NoVocals && !localIsInstrumentalVersion(title, album)
}

// sodaRankCandidates 过身份闸并按分数排序,返回可以依次尝试的曲目 id。标成没有人声、本地又不是纯音乐版的排在其余的后面
// (sodaNoVocalsElsewhere)。纯函数,便于单测。
func sodaRankCandidates(items []sodaSearchItem, artist, title, album string, durationSecs float64) []string {
	type scored struct {
		id    string
		score int
		late  bool
	}
	var kept []scored
	for _, it := range items {
		if s := sodaCandidateScore(it, artist, title, album, durationSecs); s >= 0 {
			kept = append(kept, scored{it.ID, s, sodaNoVocalsElsewhere(it, title, album)})
		}
	}
	// 稳定排序:同分时保留汽水自己的顺序(它的排序实测基本可信,只是不能**只**信它)。
	sort.SliceStable(kept, func(i, j int) bool {
		if kept[i].late != kept[j].late {
			return !kept[i].late
		}
		return kept[i].score > kept[j].score
	})
	out := make([]string, 0, len(kept))
	for _, k := range kept {
		out = append(out, k.id)
	}
	return out
}
