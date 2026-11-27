package main

import (
	"bytes"
	"compress/zlib"
	"context"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"html"
	_ "image/jpeg" // 注册 JPEG 解码器
	_ "image/png"  // 网易云取色缩略图有时是 PNG(content-type 却谎报 jpg)
	"io"
	"log"
	"log/slog"
	"net/http"
	neturl "net/url"
	"os"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

var (
	qqURLMu    sync.Mutex
	qqURLCache = newLyricResultCache[qqMusicMatch]()
)

// qqMusicURL returns the QQ Music song-detail URL for a track, resolved via
// smartbox + single-song album enrichment (see resolveQQMusicMatch). Cached per
// artist|title|album; only real song URLs are cached — the search-link fallback
// is not, so a later poll retries exact resolution.
//
// QQ 在设置里关着时不搜(lyricSourceBorrowAllowed):只认缓存里的和 QQ 客户端本机曲库里的(qqMusicMatchOffline),
// 都没有就是下面那个本地拼的搜索链接。
func qqMusicURL(ctx context.Context, artist, title, album string, durationSecs float64) string {
	if title == "" {
		return ""
	}
	var m qqMusicMatch
	if lyricSourceBorrowAllowed(ctx, lyricSourceQQ, sourceBorrowSongLink) {
		m = qqMusicMatchCached(ctx, artist, title, album, durationSecs)
	} else {
		m = qqMusicMatchOffline(ctx, artist, title, album, durationSecs)
	}
	if m.url != "" {
		return m.url
	}
	// smartbox 无结果/无标题匹配时，退回 QQ 搜索链接：桌面能打开搜索页、绝不串到错歌
	// (用户自己选)。不缓存，下次提交再试精确解析。
	return qqSearchFallbackPrefix + "w=" + neturl.QueryEscape(artist+" "+title)
}

// qqSearchFallbackPrefix 是上面那个兜底搜索链接的前缀。单独拎出来是因为调用方需要能
// **认出**这一档:它是纯本地拼接的,不需要任何网络请求就能得到,所以不能被当作"这首歌
// 解析成功了"的证据(见 enrich.go 里 resolveEnrichAsync 的全空守卫)。
const qqSearchFallbackPrefix = "https://y.qq.com/n/ryqq/search?"

// isQQSearchFallbackURL 判断一个 QQ 音乐链接是不是"没查到,给个搜索页"的兜底值。
func isQQSearchFallbackURL(u string) bool {
	return strings.HasPrefix(u, qqSearchFallbackPrefix)
}

// qqMusicMatchCached 是 qqMusicURL 的富信息版本——"搜索候选歌词"弹窗展示每条候选
// 实际匹配到的歌名/歌手/专辑时(见 enrich.go 的 fetchScoredLyricCandidatesStreaming)
// 需要这些字段,不能只要一个 URL 字符串。跟 qqMusicURL 共用同一份缓存(按
// artist|title|album 存完整 qqMusicMatch,而不是只存 url 字符串)——不管从哪个入口
// 先查到,另一个入口都能直接命中缓存,不会重复发两遍 smartbox/专辑请求。
// durationSecs:本地曲长(秒),0=不知道。参与挑选(见 qqPickCandidateWithAlbum / qqPickCandidate 的
// 时长排序键),所以也进缓存 key——同一首歌两个不同时长的本地实体(专辑版 / 节选版)是两次不同的挑选。
// 取整到秒:调用方给的时长小数位随播放器抖动,不能让 88.226 和 88.231 变成两条缓存。
func qqMusicMatchCached(ctx context.Context, artist, title, album string, durationSecs float64) qqMusicMatch {
	return qqMusicMatchWith(ctx, artist, title, album, durationSecs, true)
}

// qqMusicMatchOffline:qqMusicMatchCached 不联网的那一半 —— 缓存里的,没有再问 QQ 客户端的本机曲库(qqLocalMatch);
// 都没有返回零值。
func qqMusicMatchOffline(ctx context.Context, artist, title, album string, durationSecs float64) qqMusicMatch {
	return qqMusicMatchWith(ctx, artist, title, album, durationSecs, false)
}

// qqMusicMatchWith:online 为 false 时缓存和本机曲库都没有就返回零值,不去搜。
func qqMusicMatchWith(ctx context.Context, artist, title, album string, durationSecs float64, online bool) qqMusicMatch {
	if title == "" {
		return qqMusicMatch{}
	}
	ctx = withQQRound(ctx)
	key := artist + "|" + title + "|" + album + "|" + strconv.Itoa(int(durationSecs))
	qqURLMu.Lock()
	cachedMatch, cached := qqURLCache.get(key)
	qqURLMu.Unlock()
	// 缓存那份是搜出来的、这一轮是在放的这首时先问本地曲库,见 playingRoundWantsLocalIdentity。
	if cached && (cachedMatch.fromLocalLibrary || !playingRoundWantsLocalIdentity(ctx)) {
		return cachedMatch
	}

	// 先问 QQ 客户端自己的本地曲库要 songmid(qqlocal.go)——命中就省掉整个 smartbox
	// 搜索 + 候选打分,而且拿到的是客户端为这首歌记下的那个 mid,不是搜出来最像的那个。
	// 没命中(没装 QQ / 库里没有 / 时长闸没过)照常走网络那条,行为与接这层之前一致。
	m, viaLocal := qqLocalMatch(ctx, artist, title, album, durationSecs)
	if !viaLocal {
		if cached {
			return cachedMatch
		}
		if !online {
			return qqMusicMatch{}
		}
		m = resolveQQMusicMatch(ctx, artist, title, album, durationSecs)
	}
	// unreliable(专辑路线网络失败、这是回落结果)不进缓存:见 qqMusicMatch.unreliable 注释。
	if m.url != "" && !m.unreliable {
		qqURLMu.Lock()
		qqURLCache.put(key, m)
		qqURLMu.Unlock()
	}
	return m
}

// qqProvider 把 QQ 音乐这一路接到 LyricProvider 上:认出这首(qqMusicMatchCached)、取整行与逐字、封面、时长与语种。
// 结果的源名由调度填(runLyricProvider)。
type qqProvider struct{ desc *ProviderDescriptor }

func (p qqProvider) Descriptor() *ProviderDescriptor { return p.desc }

// DiagnosedFailure:QQ 某个接口回了拒绝码时交 qq_rejected,之后任何一个接口正常答了就清掉(qqReportRejected / qqReportAccepted)。
func (p qqProvider) DiagnosedFailure() string { return qqLastFailureReasonNow() }

func (p qqProvider) Resolve(ctx context.Context, q ProviderQuery, env RoundEnv) SourceResult {
	// 这一轮的 QQ 请求共用一份断网记录,见 qqRound。
	ctx = withQQRound(ctx)
	// qqMusicMatchCached 本身是一次网络请求(按 artist|title|album 缓存)。resolveTrackEnrichment 那边为封面 / 跳转链接
	// 另外调 qqMusicURL 时共用同一份 qqURLCache,谁先算出来谁写缓存,不要求哪边在前。
	match := qqMusicMatchCached(ctx, q.Artist, q.SourceTitle, q.Album, q.DurationSecs)
	qqMid := qqMidFromURL(match.url)
	// 曲目 ID 一到手就递给等它的源,不等下面取词:它们只要 ID,等取词就是白等。挑中那条的时长要等取词时读单曲详情才知道的,
	// 递 ID 也等到那时(下面 qqDur 那里),时长对不上本地就递空串,见 qqAMLLTrackID。
	if qqMid == "" || match.interval > 0 {
		env.PublishTrackID(qqAMLLTrackID(qqMid, q.DurationSecs, match.interval, env))
	}
	var lyr, yrc, tr, roma string
	var qqDur float64
	var qqInstrumental, qqNoLyrics, qqPlainOnly, qqOtherRecording bool
	var qqCover string
	// qqOnDevice:逐字那一轨读自本机缓存。整行接口那份照旧联网取,所以只在有逐字时算本机。
	var qqOnDevice bool
	if qqMid != "" {
		// 整行歌词与逐字(QRC)两套接口互不依赖,并发取。
		var qqLyr qqLyricResult
		lyricDone := make(chan struct{})
		go func() {
			defer close(lyricDone)
			qqLyr = qqLyric(ctx, qqMid)
		}()
		// 逐字(QRC)是完全独立的一套接口/密钥,自己失败不影响整行歌词。同一份响应还带中文译文/罗马音两轨
		// (见 qqQRCLyric 注释),时间戳与 qqLyric 的整行歌词逐行一致。
		qrc := qqQRCLyric(ctx, qqMid, q.Artist, q.SourceTitle, q.Album, q.DurationSecs)
		// qqCover:qqMid 这时已经是经过身份闸校验过的那首歌,不需要像 qqCoverFallback
		// (resolveTrackEnrichment 那条独立的封面兜底路径)那样另外核对 singer,直接取
		// cover 即可。查不到就留空(候选不拿别的封面兜底,见 rankLyricSourceResults)。
		// 排在 QRC 之后、不跟它并发:两边都读同一份单曲详情(qqSongDetail),QRC 走通时详情已在缓存里,
		// 并发的话两边同时没命中缓存,同一个详情请求会发两次。
		qqCover, _, _ = qqSongCoverAndSinger(ctx, qqMid)
		<-lyricDone
		// 挑中的那条没挂词:换同一段录音的兄弟条目取词,只换歌词,身份、封面、链接、时长、语种照旧是挑中那条的。
		qqLyr, qrc = qqLyricsWithSibling(ctx, match, qqMid, q, qqLyr, qrc)
		// 整行接口没给词时用 QRC 压出来的整行,见 qqLineLyric。
		lyr, qqInstrumental, qqNoLyrics = qqLineLyric(qqLyr, qrc), qqLyr.instrumental, qqLyr.trackFoundNoLyrics
		// 只有不带时间戳的歌词时交成 plainOnly,见 qqPlainLyric。
		if lyr == "" {
			if lyr = qqPlainLyric(qqLyr, qrc); lyr != "" {
				qqPlainOnly = true
			}
		}
		yrc, tr, roma = qrc.yrc, qrc.tr, qrc.roma
		qqOnDevice = qrc.onDevice && qrc.yrc != ""
		// QRC 正文里的 `[kana:…]` 假名标注行拼到整行歌词开头,App 侧 KanaAnnotation 才
		// 读得到(跟酷狗 LRC 自带的那一行同格式,见 qqQRCResult.kana 注释)。
		lyr = attachKanaLine(lyr, qrc.kana)
		// 专辑维度路线(resolveQQMatchViaAlbum)选中时曲目单里就带官方时长,直接用;
		// 否则只读缓存:QRC 那步走通时(它内部查过同一首的单曲详情)这里是热的,没走通
		// (会话拿不到 sid / 详情接口失败,那边不写负缓存)就留 0。srcDur 是纯透传的
		// 评测数据,不值得为它在歌词主路径上多挂一次最多 6s 的请求。
		qqDur = match.interval
		if qqDur <= 0 {
			qqDur = qqSongMetaCachedOnly(qqMid).interval
		}
		// 上面已经递过的(挑中那条自带时长)这一次不算数。
		env.PublishTrackID(qqAMLLTrackID(qqMid, q.DurationSecs, qqDur, env))
		// 挑中那条自报的时长跟本地对不上:是另一次录音,词、逐字、纯音乐和有曲无词的结论都不交;身份、封面、链接、曲目 ID
		// 照旧是它的。管住所有挑选路径(搜索、专辑路线、smartbox、后备闸)。见 09 章决策 451。
		if !qqLyricDurationFits(q.DurationSecs, qqDur, env) {
			log.Printf("lyrics: qq %s reports %.1fs against local %.1fs — another recording, lyrics not used", qqMid, qqDur, q.DurationSecs)
			lyr, yrc, tr, roma = "", "", "", ""
			qqInstrumental, qqNoLyrics, qqPlainOnly, qqOnDevice = false, false, false, false
			qqOtherRecording = true
		}
	}
	// language 跟 qqDur 同一个只读缓存、同一条"QRC 那步走通时这里是热的"理由,见上面
	// qqDur 那行注释——不为它单独发请求。
	qqMeta := qqSongMetaCachedOnly(qqMid)
	qqLang := qqCanonicalLanguage(qqMeta)
	qqNoVocals := !qqOtherRecording && qqMeta.id != 0 && qqMeta.language == qqLanguagePureMusic
	return SourceResult{lyr: lyr, yrc: yrc, tr: tr, roma: roma, matchTitle: match.title, matchArtist: match.artist, matchAlbum: match.album, matchCover: qqCover, srcDur: qqDur, language: qqLang, instrumental: qqInstrumental, noVocals: qqNoVocals, trackFoundNoLyrics: qqTrackFoundNoLyrics(qqNoLyrics, lyr, yrc), identityFromLocalClient: match.fromLocalLibrary, plainOnly: qqPlainOnly, onDevice: qqOnDevice, trackIDs: qqTrackIDs(qqMid)}
}

// qqAMLLTrackID:递给 AMLL 的曲目 ID。挑中那条的时长 src 过不了 qqLyricDurationFits 时是另一次录音,AMLL 按它的 ID 取到的
// 是那一版的词,却会顶着本地的歌名专辑去打分,所以递空串。见 09 章决策 466。
func qqAMLLTrackID(mid string, local, src float64, env RoundEnv) string {
	if mid == "" || !qqLyricDurationFits(local, src, env) {
		return ""
	}
	return mid
}

// qqLyricDurationFits:QQ 挑中那条自报的时长 src 跟本地 local 对得上 sourceDurationFits(哪边不知道都算对得上)。正在放的
// 是 QQ 音乐、本地时长落在试听范围(qqTrialMinSecs～qqTrialMaxSecs)里时不比:换不回整首时长的试听,本地报的是 60 秒。
func qqLyricDurationFits(local, src float64, env RoundEnv) bool {
	if sourceDurationFits(local, src) {
		return true
	}
	return env.ForPlayingTrack && env.PlayingPlayer() == playerQQMusic && local >= qqTrialMinSecs && local <= qqTrialMaxSecs
}

// qqSmartboxItem is one suggestion from smartbox_new.fcg (mid + song name +
// singer; no album — enriched separately via qqSongAlbum when disambiguating).
type qqSmartboxItem struct {
	Mid    string `json:"mid"`
	Name   string `json:"name"`
	Singer string `json:"singer"`
}

const qqUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Safari/537.36"

// qqSearchItem 是"歌名维度找候选"这一步的统一条目形态——两条搜索路线
// (client_search_cp 与 smartbox)的结果都归一成它,下游(resolveQQMusicMatch /
// qqCoverFallback)只认这一种。
//
// Album/Interval 只有 client_search_cp 路线填得上(smartbox 的响应里根本没有这两个
// 字段),空/0 表示"这条路线没给",调用方照旧回落到 qqSongAlbum(mid) 单独查一次。
type qqSearchItem struct {
	Mid      string
	Name     string
	Singer   string
	Album    string
	Interval float64 // 官方时长(秒),0=没给
}

// qqClientSearchResp 是 client_search_cp 在 new_json=1 下的响应形状(只声明本文件
// 用得上的字段)。
type qqClientSearchResp struct {
	Code int `json:"code"`
	Data struct {
		Song struct {
			List []struct {
				Mid      string  `json:"mid"`
				Title    string  `json:"title"`
				Interval float64 `json:"interval"`
				Singer   []struct {
					Name string `json:"name"`
				} `json:"singer"`
				Album struct {
					Name string `json:"name"`
				} `json:"album"`
			} `json:"list"`
		} `json:"song"`
	} `json:"data"`
}

// qqClientSearchItems 把 client_search_cp 的响应归一成 qqSearchItem。从发请求那步
// 单独拆出来的纯函数,好让单测拿真实响应直接验(合唱署名怎么拼、字段缺了怎么办),
// 不用起网络。
//
// 合唱署名用 "/" 拼:smartbox 对合唱本来就返回 "UMI/V" 这种形态(见 qqArtistOK 注释),
// 而 "/" 是 isArtistCreditSep 认识的分隔符——两条路线拼法一致,下游那几道身份闸
// (artistMatches / lyricSourceArtistMatches / looseContains)才不会因为换了搜索接口
// 就换一套行为。
func qqClientSearchItems(resp qqClientSearchResp) []qqSearchItem {
	var out []qqSearchItem
	for _, s := range resp.Data.Song.List {
		if s.Mid == "" {
			continue
		}
		var names []string
		for _, sg := range s.Singer {
			if n := strings.TrimSpace(sg.Name); n != "" {
				names = append(names, n)
			}
		}
		out = append(out, qqSearchItem{
			Mid:      s.Mid,
			Name:     s.Title,
			Singer:   strings.Join(names, "/"),
			Album:    s.Album.Name,
			Interval: s.Interval,
		})
	}
	return out
}

// qqSearchLimit 是 client_search_cp 一次取几条。再往上加(20/30)没有新增召回(见 qqSearchSongs ②),只是白解码。
const qqSearchLimit = 10

// qqAlbumLookupBudget 是"为了给候选补专辑名,最多额外打几次详情接口"。只有搜索结果
// 没自带专辑名的候选(smartbox 路线)才消耗它,见 resolveQQMusicMatch 里的用法。
const qqAlbumLookupBudget = 4

// qqClientSearch 打 QQ 音乐的正式搜索接口 client_search_cp。歌名维度不能只走 smartbox_new.fcg:smartbox 是搜索框自动补全、
// 不是搜索,热度门槛高,冷门曲目一条都不回,而"回 0 条"跟"QQ 根本没收录这首歌"从外面看不出区别(欧美独立/长尾曲目上
// smartbox 0 条,client_search_cp 第 1 条就是目标)。
//
// client_search_cp 裸请求就能用(不带 UA、不带 Referer 同样 200);UA/Referer 仍照发,跟本文件其它 QQ 接口一致,反爬策略随时
// 可能收紧。
//
// new_json=1 不能省:不带它响应里没有 mid / 曲名 / 专辑名(只剩歌手名和时长),下游身份闸会全部失效。
//
// 同一个接口挂在几个主机上,按 qqClientSearchBases 的顺序试,前一个失败(5xx / 拒绝码 / 被出站闸
// 的接口熔断拦下)就换下一个。单个主机上的这个接口会单独下线而同主机别的接口照常,见
// docs/features/09「QQ 主搜索的备用主机」。
//
// error 非 nil = 所有主机都没问成(超时/非 200/解码失败),跟"接口正常应答但 0 条"是两回事
// ——qqSearchSongs 靠这个区分"要不要退到 smartbox"。
//
// 问成了的(含 0 条)按查询串进 qqClientSearchCache;两个主机都是传输层失败时记这一轮断网(qqRoundNote),网关那条随之不发。
func qqClientSearch(ctx context.Context, query string) ([]qqSearchItem, error) {
	if items, ok := qqClientSearchCache.get(query); ok {
		return items, nil
	}
	if err := qqRoundSkip(ctx); err != nil {
		return nil, err
	}
	var lastErr error
	transport := 0
	for _, base := range qqClientSearchBases {
		items, err := qqClientSearchAt(ctx, base, query)
		if err == nil {
			qqClientSearchCache.put(query, items)
			return items, nil
		}
		lastErr = err
		if ctx.Err() != nil {
			return nil, lastErr
		}
		if qqIsTransportFailure(err) {
			transport++
		}
	}
	qqRoundNote(ctx, transport, len(qqClientSearchBases))
	// 网页接口几个主机都没问成:退到客户端网关的搜索(另一套后端,结果字段同形)。
	if items, err := qqMusicuSearchSongs(ctx, query); err == nil {
		qqClientSearchCache.put(query, items)
		return items, nil
	}
	return nil, lastErr
}

// qqClientSearchBases:client_search_cp 的主机,按顺序试。响应结构(new_json=1)各主机一致,
// 查无结果时都回 code 0。
var qqClientSearchBases = []string{
	"https://shc.y.qq.com/soso/fcgi-bin/client_search_cp",
	"https://c.y.qq.com/soso/fcgi-bin/client_search_cp",
}

func qqClientSearchAt(ctx context.Context, base, query string) ([]qqSearchItem, error) {
	u := base + "?format=json&new_json=1&t=0&aggr=1&cr=1&p=1&n=" +
		strconv.Itoa(qqSearchLimit) + "&w=" + neturl.QueryEscape(query)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Referer", "https://y.qq.com/")
	req.Header.Set("User-Agent", qqUA)
	resp, err := doHTTPTracked(lyricHTTPClient(qqHTTPTimeout), req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("client_search_cp status %d", resp.StatusCode)
	}
	var out qqClientSearchResp
	if err := decodeJudgedLyricSourceJSON(req, resp, qqResponseMaxBytes, &out); err != nil {
		return nil, err
	}
	// 查无结果时 code 仍是 0(实测),非 0 是服务端拒绝。
	if out.Code != 0 {
		qqReportRejected(req.URL)
		return nil, fmt.Errorf("client_search_cp code %d", out.Code)
	}
	qqReportAccepted(req.URL)
	return qqClientSearchItems(out), nil
}

// qqSmartboxAlbums 是同一个 suggest 接口的 **album 分类**——专辑维度检索路线
// (resolveQQMatchViaAlbum)用它找专辑 mid。跟 song 分类同一次请求形态,条目字段也同形
// (mid/name/singer)。error 非 nil 表示**网络层失败**(超时/非 200/解码失败),跟"接口
// 正常应答但 0 条"是两回事——专辑路线要靠这个区分"确定没有"和"这次没查成"。
func qqSmartboxAlbums(ctx context.Context, query string) ([]qqSmartboxItem, error) {
	d, err := qqSmartboxRaw(ctx, query)
	if err == nil {
		return d.Album.ItemList, nil
	}
	// smartbox 几个主机都没问成:退到客户端网关的专辑搜索。它比自动补全召回宽(会带出翻唱专辑),
	// 条目同样只用 mid / name / singer,下游 resolveQQMatchViaAlbum 那几道身份闸照过。
	if items, merr := qqMusicuSearchAlbums(ctx, query); merr == nil {
		return items, nil
	}
	return nil, err
}

// qqSmartboxCategoryList 是 smartbox 响应里一个分类的条目列表。
type qqSmartboxCategoryList struct {
	ItemList []qqSmartboxItem `json:"itemlist"`
}

type qqSmartboxData struct {
	Song  qqSmartboxCategoryList `json:"song"`
	Album qqSmartboxCategoryList `json:"album"`
}

// qqSmartboxRaw 问 smartbox 的歌曲 / 专辑分类。问成了的(含 0 条)按查询串进 qqSmartboxCache。
func qqSmartboxRaw(ctx context.Context, query string) (qqSmartboxData, error) {
	if d, ok := qqSmartboxCache.get(query); ok {
		return d, nil
	}
	var data qqSmartboxData
	err := qqTryHosts(ctx, qqWebHosts, func(host string) error {
		d, err := qqSmartboxAt(ctx, host, query)
		if err == nil {
			data = d
		}
		return err
	})
	if err == nil {
		qqSmartboxCache.put(query, data)
	}
	return data, err
}

func qqSmartboxAt(ctx context.Context, host, query string) (qqSmartboxData, error) {
	u := "https://" + host + "/splcloud/fcgi-bin/smartbox_new.fcg?_=1&cv=4747474&ct=24&format=json&is_xml=0&key=" + neturl.QueryEscape(query)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return qqSmartboxData{}, err
	}
	req.Header.Set("Referer", "https://y.qq.com/")
	req.Header.Set("User-Agent", qqUA)
	resp, err := doHTTPTracked(lyricHTTPClient(qqHTTPTimeout), req)
	if err != nil {
		return qqSmartboxData{}, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return qqSmartboxData{}, fmt.Errorf("smartbox status %d", resp.StatusCode)
	}
	var out struct {
		Code int            `json:"code"`
		Data qqSmartboxData `json:"data"`
	}
	if err := decodeJudgedLyricSourceJSON(req, resp, qqResponseMaxBytes, &out); err != nil {
		return qqSmartboxData{}, err
	}
	// 查无结果时 code 仍是 0(实测),非 0 是服务端拒绝。
	if out.Code != 0 {
		qqReportRejected(req.URL)
		return qqSmartboxData{}, fmt.Errorf("smartbox code %d", out.Code)
	}
	qqReportAccepted(req.URL)
	return out.Data, nil
}

// qqSearchQueries 是 smartbox 的"歌手+歌名"查询尝试序列。QQ 这一源对括号**格外**敏感:
// smartbox 的 key 里只要出现括号就返回 0 条(不是少几条,是一条不回),去掉括号才有
// 结果——本地标题带 "(Remastered 2014)"/"(Single Version)"/"(Taylor's Version)" 这类
// 后缀的查询词必须先剥掉括号,否则返回空跟"QQ 没收录这首歌"长得一模一样,从外面看不出来。
func qqSearchQueries(artist, title string) []string {
	var out []string
	for _, t := range searchTitleVariants(title) {
		out = append(out, strings.TrimSpace(artist+" "+t))
	}
	return out
}

// qqSearchSongs 是歌名维度找候选的唯一入口:把正式搜索接口(qqClientSearch)对每个标题变体的结果按 mid 去重合并,必要时再补
// 一次 smartbox。
//
// ① 跨变体合并,不是"第一个非空就返回":带括号和去括号的查询词结果不同,正确答案可能只在后者里(「七里香 (Live)」查带括号
// 那版只回另一场演唱会,去括号那版才有本地专辑那一场,两版都叫「七里香 (Live)」,靠专辑名才分得开)。合并之后由下游
// albumScore 分胜负,不由"哪个查询词先返回非空"决定。
//
// ② smartbox 是补充,不是兜底:client_search_cp 召回广,但排序可能把最规范的原版整个漏掉(n 开到 30 只回精选版 / Single
// Version / 重制版 / Live 版,原专辑那条一次都不出现),而 smartbox 恰恰只回那一条;反过来 smartbox 对冷门曲目整片交白卷。
//
// 补 smartbox 的条件收在"正式搜索没给出任何标题精确同名的候选"上:smartbox 的价值就是补那条最规范的版本,正式搜索已经有精确
// 同名候选时它给不出新信息。正式接口失效时结果为空、一定不含精确同名,必然补 smartbox。
// degraded:有一个标题变体、或者补的那次 smartbox 没问成 —— 这份结果可能漏了正确的那条,调用方据此不把挑出来的结论当定论缓存。
func qqSearchSongs(ctx context.Context, queries []string, title string) (_ []qqSearchItem, degraded bool) {
	var out []qqSearchItem
	seen := map[string]bool{}
	appendNew := func(items []qqSearchItem) {
		for _, it := range items {
			if it.Mid == "" || seen[it.Mid] {
				continue
			}
			seen[it.Mid] = true
			out = append(out, it)
		}
	}
	// 各标题变体并发搜,合并仍按 queries 的顺序,去重结果跟逐个搜时一样。
	perQuery := make([][]qqSearchItem, len(queries))
	failed := make([]bool, len(queries))
	var wg sync.WaitGroup
	for i, q := range queries {
		wg.Add(1)
		go func(i int, q string) {
			defer wg.Done()
			items, err := qqClientSearch(ctx, q)
			if err != nil {
				failed[i] = true
				return
			}
			perQuery[i] = items
		}(i, q)
	}
	wg.Wait()
	for i, items := range perQuery {
		appendNew(items)
		degraded = degraded || failed[i]
	}
	if qqSearchNeedsSmartboxSupplement(out, title) {
		for _, q := range queries {
			d, err := qqSmartboxRaw(ctx, q)
			if err != nil {
				degraded = true
				continue
			}
			if items := d.Song.ItemList; len(items) > 0 {
				appendNew(qqSearchItemsFromSmartbox(items))
				break
			}
		}
	}
	return out, degraded
}

// qqSearchNeedsSmartboxSupplement 判断要不要再补一次 smartbox:正式搜索的结果里已经
// 有**标题与本地曲名精确同名**的候选时就不补(理由见 qqSearchSongs 的 ② 段)。
// 一条都没搜到、或者本地曲名为空(无从判断)时一律补,这也是正式接口再次被反爬打死时
// 的降级路径。
func qqSearchNeedsSmartboxSupplement(items []qqSearchItem, title string) bool {
	if len(items) == 0 {
		return true
	}
	if normLoose(title) == "" {
		return true
	}
	for _, it := range items {
		if lyricTitleSameName(it.Name, title) {
			return false
		}
	}
	return true
}

// qqSearchItemsFromSmartbox 把 smartbox 兜底路线的结果归一成 qqSearchItem。
// Album/Interval 一律留零值——smartbox 的响应里压根没有这两个字段,留零就是在告诉
// 下游"这条路线没给,该查还得自己查",不能拿别处的值糊上去。
func qqSearchItemsFromSmartbox(items []qqSmartboxItem) []qqSearchItem {
	out := make([]qqSearchItem, 0, len(items))
	for _, it := range items {
		out = append(out, qqSearchItem{Mid: it.Mid, Name: it.Name, Singer: it.Singer})
	}
	return out
}

// qqSingerAvatar 给"历史播放 Top10 歌手"(见 topartists.go)查一张歌手头像,复用
// smartbox_new.fcg 这同一个免认证接口,但读的是响应里的"singer"分类(歌名检索只读
// "song"分类,两者是同一份 JSON 里并列的不同板块,需各自独立请求、不能共用同一个
// http.Response)。只取第一个结果,不做 artistMatches 那类严格核验——这里只是找一张
// 装饰用的头像,不是核实版权归属,找错了最多是头像不准,不像歌词/封面匹配错那样是
// 功能性 bug。查不到/网络失败返回空,调用方(topartists.go 的 resolveArtistAvatar)
// 会转去 Deezer 兜底。
// 返回 (头像 URL, definitive)。definitive 区分两种"没有":true = 服务端正常应答且
// 确定查无此人(可以放心负缓存);false = 网络/非 200/解码失败这类**暂时故障**,不能
// 当"查无"记下来 —— avatarcli 曾把两者都缓存 14 天,离线打开一次页面就让一批歌手
// 14 天只显示首字母。
// qqSingerSuggestion 是 smartbox_new.fcg "singer" 分类返回的一条建议——qqSingerAvatar
// (取头像)和 qqArtistCanonicalName(取歌手名换算,见其头注)共用同一次网络请求/同一份
// 解码,避免两个调用点各自发一遍请求。
type qqSingerSuggestion struct {
	Name string
	Pic  string
}

// qqSingerSuggestions 查 QQ 音乐的歌手搜索建议——用 qqSmartboxRaw 同一个免认证接口,读的是
// "singer"分类(歌名检索只读"song"分类,是同一份 JSON 里并列的不同板块)。
//
// 返回值第二项区分"服务端正常应答"(true,itemlist 可能是空——服务端明确说没有这个歌手)
// 和"网络/状态码/解码失败"(false,这次没查到任何结论,不代表"确认没有")——调用方各自
// 需要不同的处理:qqSingerAvatar 只在 ok=false 时报"暂时故障"，qqArtistCanonicalName
// 的缓存包装同理只在 ok=false 时不落盘负缓存。
func qqSingerSuggestions(ctx context.Context, name string) ([]qqSingerSuggestion, bool) {
	var items []qqSingerSuggestion
	err := qqTryHosts(ctx, qqWebHosts, func(host string) error {
		got, err := qqSingerSuggestionsAt(ctx, host, name)
		if err == nil {
			items = got
		}
		return err
	})
	return items, err == nil
}

// qqSingerSuggestionsAt 只换 smartbox 的主机,不退到客户端网关的歌手搜索:qqArtistCanonicalName
// 只信第一条建议、结论还会落盘,换一套排序不同的搜索当兜底,第一条可能就换了人。error 非 nil 是没问成,传输层失败原样交回。
func qqSingerSuggestionsAt(ctx context.Context, host, name string) ([]qqSingerSuggestion, error) {
	u := "https://" + host + "/splcloud/fcgi-bin/smartbox_new.fcg?_=1&cv=4747474&ct=24&format=json&is_xml=0&key=" + neturl.QueryEscape(name)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Referer", "https://y.qq.com/")
	req.Header.Set("User-Agent", qqUA)
	resp, err := doHTTPTracked(lyricHTTPClient(qqHTTPTimeout), req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, errQQNotReached
	}
	var out struct {
		Code int `json:"code"`
		Data struct {
			Singer struct {
				ItemList []struct {
					Name string `json:"name"`
					Pic  string `json:"pic"`
				} `json:"itemlist"`
			} `json:"singer"`
		} `json:"data"`
	}
	if err := decodeJudgedLyricSourceJSON(req, resp, qqResponseMaxBytes, &out); err != nil {
		return nil, err
	}
	if out.Code != 0 {
		qqReportRejected(req.URL)
		return nil, errQQNotReached
	}
	qqReportAccepted(req.URL)
	items := make([]qqSingerSuggestion, 0, len(out.Data.Singer.ItemList))
	for _, it := range out.Data.Singer.ItemList {
		items = append(items, qqSingerSuggestion{Name: it.Name, Pic: it.Pic})
	}
	return items, nil
}

func qqSingerAvatar(ctx context.Context, name string) (string, bool) {
	items, ok := qqSingerSuggestions(ctx, name)
	if !ok {
		return "", false
	}
	if len(items) == 0 {
		return "", true // 服务端明确说没有这个歌手
	}
	// 只认名字对得上的那条:建议列表的第一条常常是别人(「Wanting」第一条是无关歌手「婉婷」,见
	// qqArtistCanonicalName 头注),头像又要缓存 14 天。都对不上就当这边没有,交给 Deezer 那条腿。
	pic := ""
	for _, it := range items {
		if avatarNameMatches(name, it.Name) {
			pic = it.Pic
			break
		}
	}
	if pic == "" {
		return "", true
	}
	// 接口给的是 150x150 缩略图(跟 qqSongCoverAndSinger 拼专辑封面同一个 CDN 套路),把
	// 分辨率前缀换成 300x300、协议换成 https 同一个 mid 也能取到更清晰的图;页面本身全程
	// https,混合内容图片在部分浏览器/CSP 下有被拦截风险,统一升级更稳妥。
	//
	// 走 qqCoverAtEdge,别写死 `Replace("R150x150","R300x300")`:接口换成别的档(200/240…)时那样会静默不生效、留着一张小图。
	// 这里仍然只提到 300:这个 URL 的消费方是网页「历史播放 Top10 歌手」那排小头像,不是歌词窗口那张大卡,提到 800 只是白烧流量。
	pic = qqCoverAtEdge(pic, "300")
	pic = strings.Replace(pic, "http://", "https://", 1)
	return pic, true
}

// qqArtistCanonicalName 用 QQ 音乐自己的歌手搜索建议,把一个罗马化/英文歌手名换成 QQ 曲库认得的写法(通常是中文名)。补的是通用
// 链路 canonicalArtistViaMusicBrainz/musicBrainzArtistAliases 在"罗马化姓名 → 中文艺人"上的两类缺口:MusicBrainz 查不到(别名
// 登记不覆盖),或查错人(同名撞车:对 "David Tao" 排第一的是一位无关的德国音乐人,对 "Lexie Liu" 给出另一个人)。
//
// 只看第一条建议,不扫描整份列表。这份接口是模糊补全,不是身份核验:列表越往后越不相关("Prince" 的第二条是一位毫不相关的
// 华语歌手,扫描全部取第一个含汉字的会把 Prince 的播放量错记到她名下);第一条也可能同名撞车("Wanting" 第一条是另一位叫
// 「婉婷」的歌手,曲婉婷在第二条)。没有哪种"扫描位置"能同时躲开两类坑;只信第一条覆盖了绝大多数场景,而"查不到"会诚实地
// 退回调用方的下一级信号(resolveGenericArtistCanonicalName 里的手工表),查错答案却会被当成确定结果写进展示字段。已知撞不上的
// ("wanting"、"hikaru utada")留在 artistAliasTable 里。
//
// 第二个返回值:问成了没有(服务端正常应答,哪怕说没有)。没问成的不能缓存成「没有」。
func qqArtistCanonicalName(rawArtist string) (string, bool) {
	items, ok := qqSingerSuggestions(context.Background(), rawArtist)
	if !ok {
		return "", false
	}
	if len(items) == 0 {
		return "", true
	}
	return pickQQArtistCanonicalName(items[0].Name, rawArtist), true
}

// pickQQArtistCanonicalName 是上面查询的判据部分,拆出来纯函数好测:命中的建议必须
// 含汉字(否则跟原始罗马化写法没有信息增量),且不能(忽略大小写/空格后)原样等于
// 输入本身——避免把查询词自己当成"解析结果"回传。
//
// 这里没有 artistMatches 那类严格核验(这里没有具体曲目可比对),置信度来自 QQ 自己
// 的搜索排序;调用方如果需要更高置信度(比如直接展示成正式署名),应该结合别的信号
// 交叉验证,不要单独当作绝对真相。
func pickQQArtistCanonicalName(suggestion, rawArtist string) string {
	suggestion = strings.TrimSpace(suggestion)
	if suggestion == "" || !containsHan(suggestion) {
		return ""
	}
	if normLoose(suggestion) == normLoose(rawArtist) {
		return ""
	}
	return suggestion
}

// qqArtistNameCache 是 qqArtistCanonicalName 的持久化缓存,跟 artistAliasCache/
// mbPrimaryNameCache 同一套"查一次永久生效,但只有查到非空结果才落盘"的规则(理由见
// musicbrainz.go 里 saveArtistAliasCache 前的注释——一次偶发的网络/接口故障不该把
// 一位歌手永久钉死在"没有中文名"上)。
var (
	qqArtistNameMu    sync.Mutex
	qqArtistNameCache = map[string]string{}
	// qqArtistNameRetryAt:没问成(网络 / 接口故障)的名字什么时候再问。不记进 qqArtistNameCache:那份在内存里
	// 一直有效,一次偶发超时会让这位歌手在本进程余下的时间里都拿不到中文名。
	qqArtistNameRetryAt = map[string]time.Time{}
	qqArtistNamePath    string
	qqArtistNameDirty   bool
)

func loadQQArtistNameCache(path string) {
	qqArtistNamePath = path
	data, err := os.ReadFile(path)
	if err != nil {
		noteFileErr("read", path, err)
		return
	}
	var m map[string]string
	if err := json.Unmarshal(data, &m); err == nil && m != nil {
		qqArtistNameMu.Lock()
		qqArtistNameCache = m
		qqArtistNameMu.Unlock()
		noteCacheLoaded(path, fmt.Sprintf("%d QQ artist names", len(m)))
	}
}

func saveQQArtistNameCache() {
	qqArtistNameMu.Lock()
	if !qqArtistNameDirty || qqArtistNamePath == "" {
		qqArtistNameMu.Unlock()
		return
	}
	keep := make(map[string]string, len(qqArtistNameCache))
	for k, v := range qqArtistNameCache {
		if v != "" {
			keep[k] = v
		}
	}
	path := qqArtistNamePath
	qqArtistNameDirty = false
	qqArtistNameMu.Unlock()
	mergeMissingFromDisk(path, keep, func(v string) bool { return v != "" })
	data, err := json.Marshal(keep)
	if err != nil {
		return
	}
	if err := writeFileAtomic(path, data); err != nil {
		slog.Error("save QQ artist name cache", "err", err)
	}
}

// cachedQQArtistCanonicalName 是 qqArtistCanonicalName 的缓存包装,跟
// canonicalArtistViaMusicBrainz 同一个模式:containsHan 守卫(已经是中文标签的不必
// 查)、查一次缓存住。
// qqArtistCanonicalNameFromCache 只读 cachedQQArtistCanonicalName 的缓存，判据同它。
func qqArtistCanonicalNameFromCache(rawArtist string) string {
	rawArtist = strings.TrimSpace(rawArtist)
	if rawArtist == "" || containsHan(rawArtist) {
		return ""
	}
	qqArtistNameMu.Lock()
	defer qqArtistNameMu.Unlock()
	return qqArtistNameCache[rawArtist]
}

// qqArtistNameRetryAfter:QQ 规范名没问成之后隔多久再问。
const qqArtistNameRetryAfter = 10 * time.Minute

// cachedQQArtistCanonicalName:rawArtist 在 QQ 音乐歌手搜索建议里的中文名,查一次缓存住;已经带汉字的不查。
//
// QQ 在设置里关着时只读缓存、不问(lyricSourceBorrowAllowed)。
func cachedQQArtistCanonicalName(ctx context.Context, rawArtist string) string {
	rawArtist = strings.TrimSpace(rawArtist)
	if rawArtist == "" || containsHan(rawArtist) {
		return ""
	}

	qqArtistNameMu.Lock()
	if v, ok := qqArtistNameCache[rawArtist]; ok {
		qqArtistNameMu.Unlock()
		return v
	}
	retryAt := qqArtistNameRetryAt[rawArtist]
	qqArtistNameMu.Unlock()
	if artistCanonicalCacheOnly || time.Now().Before(retryAt) {
		return "" // 见 musicbrainz.go artistCanonicalCacheOnly
	}
	if !lyricSourceBorrowAllowed(ctx, lyricSourceQQ, sourceBorrowArtistName) {
		return ""
	}

	resolved, ok := qqArtistCanonicalName(rawArtist)

	qqArtistNameMu.Lock()
	if !ok {
		qqArtistNameRetryAt[rawArtist] = time.Now().Add(qqArtistNameRetryAfter)
		qqArtistNameMu.Unlock()
		return ""
	}
	delete(qqArtistNameRetryAt, rawArtist)
	qqArtistNameCache[rawArtist] = resolved
	if resolved != "" {
		qqArtistNameDirty = true
	}
	qqArtistNameMu.Unlock()
	saveQQArtistNameCache()
	return resolved
}

// qqSongAlbum returns the album name for a QQ song mid via qqSongDetail. Empty on any
// failure — callers treat that as "unknown album" and fall back to name-based selection.
func qqSongAlbum(ctx context.Context, mid string) string {
	d, _ := qqSongDetail(ctx, mid)
	return d.albumName
}

// QQ 音乐图床的尺寸档写在**路径**里(`T002R300x300M000<mid>.jpg`),换个数字就换一档。
// 800 是天花板:对两个不同的 album mid 各测一轮,300/500/800 都 200,
// 1000 与 2000 都 404。不带 Referer 也照给(实测 200)。歌词窗口那张封面卡满幅是
// 820px(0.279×1470pt 窗宽 ×2),300px 会被放大 2.73 倍、明显模糊,必须取到 800。
const qqCoverMaxEdge = "800"

// qqCoverSizeRe 匹配 QQ 图床路径里的那一段尺寸档。T001 是歌手头像、T002 是专辑封面,
// 两种前缀同一套规则(都实测过 800 给图),所以只认 `T<数字>R` 这个形状、不写死前缀。
var qqCoverSizeRe = regexp.MustCompile(`(T[0-9]+R)[0-9]+x[0-9]+(M)`)

// qqCoverAtEdge 把一条 QQ 图床 URL 的尺寸档换成 edge。不是 QQ 图床、或路径里没有那一段
// 时原样返回 —— 判 host 而不是光看形状:别的图源万一路径里也有类似片段,改了就是 404。
func qqCoverAtEdge(raw, edge string) string {
	if raw == "" || edge == "" {
		return raw
	}
	if !strings.Contains(raw, "y.qq.com/music/photo_new/") &&
		!strings.Contains(raw, "y.gtimg.cn/music/photo_new/") {
		return raw
	}
	if !qqCoverSizeRe.MatchString(raw) {
		return raw
	}
	return qqCoverSizeRe.ReplaceAllString(raw, "${1}"+edge+"x"+edge+"${2}")
}

// qqAlbumCoverURL 按专辑 mid 拼封面 URL,取图床能给的最大一档(见 qqCoverMaxEdge)。
func qqAlbumCoverURL(albumMid string) string {
	if albumMid == "" {
		return ""
	}
	return "https://y.qq.com/music/photo_new/T002R" + qqCoverMaxEdge + "x" + qqCoverMaxEdge +
		"M000" + albumMid + ".jpg"
}

// qqCoverAlbumMidRe 匹配 QQ 专辑封面地址(qqAlbumCoverURL 拼的那种)里的专辑 mid。T002 是专辑封面,T001 的歌手头像不认。
var qqCoverAlbumMidRe = regexp.MustCompile(`/music/photo_new/T002R[0-9]+x[0-9]+M000([0-9A-Za-z]+)\.jpg`)

// qqCoverAlbumMid 从 QQ 专辑封面的地址取出专辑 mid;不是 QQ 图床、或者认不出来时返回空。
func qqCoverAlbumMid(url string) string {
	if !strings.Contains(url, "y.qq.com/music/photo_new/") && !strings.Contains(url, "y.gtimg.cn/music/photo_new/") {
		return ""
	}
	if m := qqCoverAlbumMidRe.FindStringSubmatch(url); m != nil {
		return m[1]
	}
	return ""
}

// qqSongCoverAndSinger returns (album cover URL, primary singer name, album name) for a QQ
// song mid via qqSongDetail. The singer is
// returned so callers can re-verify identity before trusting the cover (a QQ
// smartbox hit can itself be a fan/cover account; see qqCoverFallback); the album
// name is the album the cover belongs to on QQ, which is what cover_album records.
func qqSongCoverAndSinger(ctx context.Context, mid string) (cover, singer, album string) {
	d, ok := qqSongDetail(ctx, mid)
	if !ok || d.albumMid == "" {
		return "", "", ""
	}
	if len(d.singers) > 0 {
		singer = d.singers[0].name
	}
	return qqAlbumCoverURL(d.albumMid), singer, d.albumName
}

// qqSongCatalogMids 取一首歌的 专辑 mid 与 首位歌手 mid —— 歌词窗口「前往专辑/前往艺人」
// 在播放器是 QQ 音乐时要的就是这两个,页面路由分别是 y.qq.com/n/ryqq/albumDetail/<mid>
// 与 /n/ryqq/singer/<mid>(实测都 302 到 /n/ryqq_v2/…,与代码在用的 songDetail 同族)。
//
// 多歌手只取第一位:QQ 的歌手页是一人一页,合唱曲目没有"这首歌的歌手页"这种东西,
// 取主歌手是唯一说得通的选择(与 CanonicalArtist 只在单一歌手时才给值同一个取向)。
//
// QQ 在设置里关着时不问单曲详情(lyricSourceBorrowAllowed),只认这一进程里已经取到过的(qqSongDetailCached)。
func qqSongCatalogMids(ctx context.Context, mid string) (albumMid, singerMid string) {
	if mid == "" {
		return "", ""
	}
	var d qqSongDetailInfo
	var ok bool
	if lyricSourceBorrowAllowed(ctx, lyricSourceQQ, sourceBorrowSongLink) {
		d, ok = qqSongDetail(ctx, mid)
	} else {
		d, ok = qqSongDetailCached(mid)
	}
	if !ok {
		return "", ""
	}
	if len(d.singers) > 0 {
		singerMid = d.singers[0].mid
	}
	return d.albumMid, singerMid
}

// qqCoverFallback 在网易云曲库里没有这位歌手的真身时(版权整体下架的歌手在网易云上只剩仿冒号,见 artistMatches 注释)从 QQ 音乐
// 取官方封面。smartbox 搜索结果和详情接口的歌手字段两处都要求严格(非宽松)歌手匹配,QQ 那边的仿冒号/翻唱号哪一步都混不进来。
// 第二个返回值是 QQ 音乐核实过的官方歌手名,用来统一同一歌手在历史记录里时而中文时而英文、时而全大写的写法(PRINCE/Prince)。
// 第三个返回值是这张封面在 QQ 上所属的专辑(单曲详情里的专辑名),调用方记进 cover_album(见 03 章决策 47)。
//
// 有专辑名时跟 resolveQQMusicMatch 用同一套专辑感知挑选(qqPickCandidateWithAlbum,按 albumScore 选最贴合本地专辑的那条),
// 单独过一遍下面的身份校验:只取 smartbox 第一条身份对得上的,同一首歌被合辑/精选集顶替时就会拿到精选集封面。通不过(或
// 没传专辑名)时退回"逐条按 smartbox 原始顺序试、第一条双重校验通过就用"。
//
// QQ 在设置里关着时不搜(lyricSourceBorrowAllowed),当作没有。
func qqCoverFallback(ctx context.Context, artist, title, album string) (cover, canonicalArtist, coverAlbum string) {
	if artist == "" || title == "" {
		return "", "", ""
	}
	if !lyricSourceBorrowAllowed(ctx, lyricSourceQQ, sourceBorrowCover) {
		return "", "", ""
	}
	ctx = withQQRound(ctx)
	// 跟 netease.go 里 chosen 分支同样的道理:本地标签本来就是多人合credit(如"Prince
	// & The Revolution")时,QQ 的 singer 字段可能只单独记了其中一位——不把这个当统一
	// 歌手名用,避免悄悄丢掉本地已经写全的合作者;封面照常正常解析,不受影响。
	singleArtist := len(artistCreditParts(artist)) < 2
	var cands []qqCand
	items, _ := qqSearchSongs(ctx, qqSearchQueries(artist, title), title)
	for _, it := range items {
		if it.Mid == "" || !lyricTitleAccepted(it.Name, title) ||
			!artistMatches(it.Singer, artist) {
			continue
		}
		// exact / sameNumber 跟 resolveQQMusicMatch 的同一含义。
		cands = append(cands, qqCand{mid: it.Mid, title: it.Name, artist: it.Singer, album: it.Album,
			interval: it.Interval, exact: lyricTitleSameName(it.Name, title), sameNumber: lyricTitleSameNumber(it.Name, title)})
	}
	tryCand := func(c qqCand) (string, string, string, bool) {
		cover, singer, coverAlbum := qqSongCoverAndSinger(ctx, c.mid)
		if cover == "" || !artistMatches(singer, artist) {
			return "", "", "", false
		}
		if !singleArtist {
			return cover, "", coverAlbum, true
		}
		return cover, singer, coverAlbum, true
	}
	if album != "" {
		// 挑选跟 resolveQQMusicMatch 用同一个函数:条数上限只约束要另查一次专辑名的候选(搜索结果自带专辑名的全部参与比较),
		// 别按前几条一刀切 —— 本地专辑那一版排在后面时会回落成合辑封面。这里没有本地时长,传 0。
		best, ok, _ := qqPickCandidateWithAlbum(cands, artist, album, 0, func(mid string) string { return qqSongAlbum(ctx, mid) })
		if ok {
			if cover, singer, coverAlbum, ok := tryCand(best); ok {
				return cover, singer, coverAlbum
			}
		}
	}
	for _, c := range cands {
		if cover, singer, coverAlbum, ok := tryCand(c); ok {
			return cover, singer, coverAlbum
		}
	}
	return "", "", ""
}

// qqResponseMaxBytes QQ 各个 JSON 接口(搜索、联想、musicu、详情)一次应答读多少为止。正常应答几十 KB。
const qqResponseMaxBytes = 4 << 20

// qqArtistOK reports whether singer counts as an identity match for artist under
// the given strictness. artist=="" 表示调用方本来就没有可比对的歌手名，视为通过
// (标题匹配已经把关)。strict 用 artistMatches(逐段精确相等)；否则退化到 looseArtistContains
// (规整后互相包含)——比 artistMatches 宽松，但仍要求歌手名字面上沾得上边，不是零校验。
func qqArtistOK(strict bool, singer, artist string) bool {
	if artist == "" {
		return true
	}
	if strict {
		// strict 档用 lyricSourceArtistMatches 而不是 artistMatches:QQ 的合唱署名用斜杠(「UMI/V」),本地标签「UMI & 金泰亨」
		// 在 artistMatches 下两档全拒(loose 的 looseContains("umiv","umi金泰亨") 同样不含),段集交集档正好补这个洞。
		// 防仿冒守卫见 lyricSourceArtistMatches 注释。
		return lyricSourceArtistMatches(singer, artist)
	}
	return looseArtistContains(singer, artist)
}

// qqMusicMatch 是 resolveQQMusicMatch 选中同一个 mid 时顺带就已经拿到的
// 匹配信息——title/artist 来自 smartbox 搜索结果本身(it.Name/it.Singer),album 来自
// (如果查询带了专辑名)顺带查过的 qqSongAlbum(mid)。给"搜索候选歌词"弹窗展示用,不
// 参与任何匹配/打分逻辑。
//
// interval 只有专辑维度路线(resolveQQMatchViaAlbum)会填:GetAlbumSongList 顺带给了
// 每首的官方时长(秒),enrich.go 把它当 srcDur 透传给打分;smartbox 路线拿不到时长,留 0
// (那边照旧走 qqSongMetaCachedOnly 的"QRC 路径查过详情就有"的只读缓存)。
//
// unreliable:专辑维度路线因网络层失败没能给出结论、这个 match 是回落的歌名维度结果时
// 置位——qqMusicMatchCached 见它就不写缓存,下一轮重搜有机会翻案(不置位的话,一次
// smartbox 超时就把录音室版按 artist|title|album 钉进本进程的 qqURLCache,到期之前一直是它)。
type qqMusicMatch struct {
	url, title, artist, album string
	interval                  float64
	unreliable                bool
	// fromLocalLibrary:这个 mid 读自 QQ 客户端本地曲库(qqLocalMatch),不是 smartbox
	// 搜出来的。透传给 lyricCandidate.identityFromLocalClient,是同源加权的准入条件之一 ——
	// 歌词正文仍然联网取,但"是哪首歌"这一步没有经过挑选,不存在挑错版本的余地。
	fromLocalLibrary bool
	// searchItems:挑出这一条时歌名维度搜回来的全部结果,挑中那条没词时从里面找兄弟条目(qqLyricSiblings)。
	// 本机曲库认出的身份没有搜索结果,是 nil。
	searchItems []qqSearchItem
}

// qqCand 是歌名维度的一条候选。放在包级是为了让 qqCollectCandidates 能被单测直接调——
// 身份闸怎么放行、以及"搜索结果自带的专辑名/时长有没有一路透传到候选上"这类逻辑必须
// 能脱离网络单独测(变异测试在 pickQQAlbumTrack 上暴露过同型盲区,这里照同样的处置拆出来测)。
type qqCand struct {
	mid, title, artist string
	album              string  // 搜索结果自带的专辑名(client_search_cp 路线才有),空=要另外查
	interval           float64 // 搜索结果自带的官方时长(秒),0=没给
	exact              bool    // name 与 title 逐字同名(lyricTitleSameName)→ 规范版,避开 纯音乐/串烧/live 变体
	sameNumber         bool    // 本地歌名带编号,name 带着同一个号(lyricTitleSameNumber),排在只是 exact 的前面
}

// qqCollectCandidates 按标题闸 + 身份闸把搜索结果筛成候选,并把搜索结果自带的
// 专辑名/时长原样带上。strict 的两档含义见 qqArtistOK。
func qqCollectCandidates(items []qqSearchItem, artist, title string, strict bool) []qqCand {
	var cs []qqCand
	for _, it := range items {
		if it.Mid == "" || !lyricTitleAccepted(it.Name, title) ||
			!qqArtistOK(strict, it.Singer, artist) {
			continue
		}
		cs = append(cs, qqCand{
			mid: it.Mid, title: it.Name, artist: it.Singer,
			album: it.Album, interval: it.Interval,
			exact: lyricTitleSameName(it.Name, title), sameNumber: lyricTitleSameNumber(it.Name, title),
		})
	}
	return cs
}

// qqGateCandidates 按身份闸挑候选:先严格档、再宽松档(见 qqArtistOK),两档都一条没放行时走 qqFallbackCandidates。
// 搜索一条结果都没有时直接交空:后备闸要问的歌手联想(联网)没有条目可比。挑出来的再过 qqPreferVersionMatch。
func qqGateCandidates(ctx context.Context, items []qqSearchItem, artist, title, album string, durationSecs float64) []qqCand {
	if len(items) == 0 {
		return nil
	}
	cands := qqCollectCandidates(items, artist, title, true)
	if len(cands) == 0 {
		cands = qqCollectCandidates(items, artist, title, false) // artistMatches 太严格(跨平台歌手名写法不同)时放宽成 looseArtistContains,但仍要求歌手名沾边
	}
	if len(cands) == 0 {
		cands = qqFallbackCandidates(items, artist, title, album, durationSecs, func() string { return qqArtistAlias(ctx, artist) })
	}
	return qqPreferVersionMatch(cands, title, album)
}

// qqPreferVersionMatch:候选里有版本限定词跟本地对得上的(versionTagsMismatchIgnoringLanguage,忽略国语 / 粤语这类语种标记),
// 就剔掉对不上的(伴奏、现场、混音这类);一条都对不上时原样交回,由打分层按版本不符扣分。是偏好不是闸:只有错版本时
// 照旧交出去。语种版本交给批级判决(09 章决策 44),这里不比,别改成 versionTagsMismatch。见 09 章决策 419。
func qqPreferVersionMatch(cands []qqCand, title, album string) []qqCand {
	var kept []qqCand
	for _, c := range cands {
		if !versionTagsMismatchIgnoringLanguage(title, album, c.title, c.album, true) {
			kept = append(kept, c)
		}
	}
	if len(kept) == 0 || len(kept) == len(cands) {
		return cands
	}
	return kept
}

// qqFallbackDurationTolerance:后备闸里自报时长差多少以内才收。比打分层的 12% 严:这几档少了歌名或歌手其中一样的
// 直接佐证,只剩时长把关。
const qqFallbackDurationTolerance = 0.03

// qqAlbumDurationMaxDiffSecs:qqFallbackCandidates ③ 歌名对不上时,自报时长跟本地差多少秒以内才收。
const qqAlbumDurationMaxDiffSecs = 1.0

// qqFallbackCandidates 是两档歌手闸都一条没放行时的后备,按顺序试,前一档有结果就用它;每一档都过版本闸
// (versionTagsRejected,按完整的本地歌名判):
//
//	① 歌名的「 - 尾段」写法(dashTailAsBracket):QQ 一侧(「X - Explicit Ver.」)改成括号再过歌名闸,自报时长要在
//	   sourceDurationFits 以内;本地一侧(「X - 电视剧《Y》主题曲」)也改成括号,自报时长差要在
//	   qqFallbackDurationTolerance 以内。
//	② 这位歌手在 QQ 上的另一个署名(alias,比如日文名在 QQ 上署中文译名,见 qqArtistAlias):按它过严格档
//	   歌手闸,歌名闸含 ① 的两种写法,自报时长差要在 qqFallbackDurationTolerance 以内。alias 按需取(要联网),
//	   返回空串就跳过这一档。
//	③ 歌名对不上(另一种文字的原名、异体字):歌手(严格档)和专辑(albumScore ≥ 100)对得上、自报时长跟本地差
//	   qqAlbumDurationMaxDiffSecs 以内,而且搜索结果里只有这一条;这一条的歌名跟本地明摆着两首歌的不收
//	   (albumPickTitleContradicts,同一张专辑里两首时长只差零点几秒的歌)。
//
// 见 09 章决策 144、452。
func qqFallbackCandidates(items []qqSearchItem, artist, title, album string, durationSecs float64, alias func() string) []qqCand {
	byArtist := func(singer string) bool { return qqArtistOK(true, singer, artist) || qqArtistOK(false, singer, artist) }
	if cs := qqDashTailCandidates(items, title, album, durationSecs, byArtist, false); len(cs) > 0 {
		return cs
	}
	if a := alias(); a != "" {
		byAlias := func(singer string) bool { return qqArtistOK(true, singer, a) }
		if cs := qqDashTailCandidates(items, title, album, durationSecs, byAlias, true); len(cs) > 0 {
			return cs
		}
	}
	return qqAlbumDurationCandidates(items, artist, title, album, durationSecs)
}

// qqDashTailCandidates 是 qqFallbackCandidates 的 ①(viaAlias=false)和 ②(viaAlias=true)。
func qqDashTailCandidates(items []qqSearchItem, title, album string, durationSecs float64, artistOK func(singer string) bool, viaAlias bool) []qqCand {
	local := dashTailAsBracket(title)
	var cs []qqCand
	for _, it := range items {
		if it.Mid == "" || !artistOK(it.Singer) || versionTagsRejected(title, album, durationSecs, it.Name, it.Album, it.Interval) {
			continue
		}
		name := dashTailAsBracket(it.Name)
		near := durationsWithin(it.Interval, durationSecs, qqFallbackDurationTolerance)
		var ok bool
		switch {
		case viaAlias:
			ok = near && (lyricTitleAccepted(it.Name, title) || lyricTitleAccepted(name, title) || lyricTitleAccepted(name, local))
		case name != it.Name && lyricTitleAccepted(name, title):
			ok = sourceDurationFits(durationSecs, it.Interval)
		default:
			ok = local != title && near && lyricTitleAccepted(name, local)
		}
		if ok {
			cs = append(cs, qqCand{mid: it.Mid, title: it.Name, artist: it.Singer, album: it.Album, interval: it.Interval,
				exact: lyricTitleSameName(it.Name, title), sameNumber: lyricTitleSameNumber(it.Name, title)})
		}
	}
	return cs
}

// qqAlbumDurationCandidates 是 qqFallbackCandidates 的 ③。
func qqAlbumDurationCandidates(items []qqSearchItem, artist, title, album string, durationSecs float64) []qqCand {
	if album == "" || durationSecs <= 0 {
		return nil
	}
	var hit []qqCand
	for _, it := range items {
		d := it.Interval - durationSecs
		if d < 0 {
			d = -d
		}
		if it.Mid == "" || it.Interval <= 0 || d > qqAlbumDurationMaxDiffSecs || !qqArtistOK(true, it.Singer, artist) ||
			albumScore(it.Album, album) < 100 || versionTagsRejected(title, album, durationSecs, it.Name, it.Album, it.Interval) {
			continue
		}
		hit = append(hit, qqCand{mid: it.Mid, title: it.Name, artist: it.Singer, album: it.Album, interval: it.Interval})
	}
	if len(hit) != 1 || albumPickTitleContradicts(title, album, hit[0].title) {
		return nil
	}
	return hit
}

// qqMergeSearchItems 把 more 里没出现过的条目(按 mid)接在 items 后面。
func qqMergeSearchItems(items, more []qqSearchItem) []qqSearchItem {
	seen := make(map[string]bool, len(items))
	for _, it := range items {
		seen[it.Mid] = true
	}
	for _, it := range more {
		if it.Mid != "" && !seen[it.Mid] {
			seen[it.Mid] = true
			items = append(items, it)
		}
	}
	return items
}

var (
	qqArtistAliasMu    sync.Mutex
	qqArtistAliasCache = map[string]string{}
)

// qqArtistAlias 是这位歌手在 QQ 上的另一个署名,只给 qqFallbackCandidates ② 过歌手闸用,不进展示。手工别名表
// (knownArtistAlias)里有就用表里的;否则用 QQ 歌手联想的第一个名字(联想会认错人,所以 ② 还要卡时长)。纯中文名
// 不查:QQ 上就是这个写法,繁简体差异歌手闸自己认。跟原名规整后相同的不算。按歌手名缓存在进程里,联想没问成不缓存。
// ctx 是这一轮歌词搜索的:停止搜索、切歌时联想跟着停,后台补搜的请求也按后台档排队。
func qqArtistAlias(ctx context.Context, artist string) string {
	artist = strings.TrimSpace(artist)
	if artist == "" || (containsHan(artist) && !containsKana(artist)) {
		return ""
	}
	if a := knownArtistAlias(artist); a != "" && normLoose(a) != normLoose(artist) {
		return a
	}
	qqArtistAliasMu.Lock()
	if v, ok := qqArtistAliasCache[artist]; ok {
		qqArtistAliasMu.Unlock()
		return v
	}
	qqArtistAliasMu.Unlock()
	items, ok := qqSingerSuggestions(ctx, artist)
	if !ok {
		return ""
	}
	alias := ""
	if len(items) > 0 {
		if n := strings.TrimSpace(items[0].Name); n != "" && normLoose(n) != normLoose(artist) {
			alias = n
		}
	}
	qqArtistAliasMu.Lock()
	qqArtistAliasCache[artist] = alias
	qqArtistAliasMu.Unlock()
	return alias
}

// qqCandAlbumName 决定拿哪个专辑名去 albumScore:搜索结果自带就用自带的
// (client_search_cp 路线本来就返回专辑名),没有才回落到单曲详情多打一次请求。
//
// 单独拆成一个函数不是洁癖:变异测试确认,这段逻辑内联在
// resolveQQMusicMatch/qqCoverFallback 这两个**必须联网**的函数里时,把它整段改回
// "永远重新查",单测全绿——也就是"自带专辑名到底有没有被用上"根本没人守。
func qqCandAlbumName(inline string, fetch func() string) string {
	if inline != "" {
		return inline
	}
	return fetch()
}

// qqCreditSetEqual 判断候选的署名与本地署名是同一组人(规整后逐段相等,不计顺序)。跟 lyricSourceArtistMatches 那种"有交集就
// 算数"的身份闸不是一回事:那是准入闸,宽一点才不会把跨平台写法差异挡在门外;这个只用作最后一档 tiebreak,专门区分"同名同专辑、
// 但一条是独唱一条是合唱"。QQ 上同一张专辑里同名的独唱版与合唱版,albumScore 都是 200、都不是标题精确同名,不比署名的话胜负
// 只由排序决定,而排序是 searchTitleVariants 的约定顺带决定的,不是可靠信号。
func qqCreditSetEqual(singer, artist string) bool {
	if singer == "" || artist == "" {
		return false
	}
	a, b := artistCreditParts(singer), artistCreditParts(artist)
	if len(a) == 0 || len(a) != len(b) {
		return false
	}
	left := map[string]int{}
	for _, p := range a {
		left[p]++
	}
	for _, p := range b {
		if left[p] == 0 {
			return false
		}
		left[p]--
	}
	return true
}

// qqMatchFromCand 把一条候选装成 qqMusicMatch。三个出口共用这一处:各写一份的话漏掉 album/interval 里任何一个都不会报错,
// 只会静默少一个打分信号(专辑名喂 versionTagsMismatch,时长喂 sourceDurationMismatchPenalty)。单测守这一处。
func qqMatchFromCand(c qqCand, unreliable bool) qqMusicMatch {
	return qqMusicMatch{
		url: qqSongURL(c.mid), title: c.title, artist: c.artist,
		album: c.album, interval: c.interval, unreliable: unreliable,
	}
}

// qqPickCandidate 在候选里挑冠军。两档优先级,同档取先出现的那条(搜索接口按相关度
// 排序,首条通常是规范版):
//
//	① 标题精确同名 —— 避开 纯音乐/串烧/live 这类变体,权重最高;本地歌名带编号时,编号也对得上的(sameNumber)
//	   排在只是精确同名的前面;
//	② 署名恰好是同一组人 —— 只作同档内的 tiebreak,区分独唱/合唱,见 qqCreditSetEqual。
//
// qqPickCandidateWithAlbum 是 resolveQQMusicMatch 里"有本地专辑名"那一档的挑选:按 albumScore
// 去重、编号也对得上 > 标题精确同名 > 专辑分 > 署名同组人。原是那个函数里的内联循环,原样提成纯函数
// (lookupAlbum 是"候选没自带专辑名时去查一次"的注入点,生产传 qqSongAlbum,检索层金标传恒空),
// 理由同 enrich.go 的 rankLyricSourceResults:测试跑生产同一份代码。返回 haveBest=false 表示
// 没有任何候选够格(专辑对不上且标题也非精确同名)。
func qqPickCandidateWithAlbum(cands []qqCand, artist, album string, durationSecs float64, lookupAlbum func(mid string) string) (best qqCand, haveBest bool, bestScore int) {
	bestSameNumber, bestExact, bestCreditEq, bestFits := false, false, false, false
	// 条数上限只约束**需要额外发一次详情请求**的候选(上限的初衷就是别为一首歌
	// 反复打详情接口)。client_search_cp 路线的专辑名是搜索结果自带的、不花请求,
	// 全部参与比较——这个上限当年是照着 smartbox"短而紧"的候选表定的,套在一次回
	// 十条的正式搜索结果上会把正确的那条挡在门外。
	fetched := 0
	for _, c := range cands {
		if c.album == "" && fetched >= qqAlbumLookupBudget {
			continue
		}
		if c.album == "" {
			fetched++
		}
		candAlbum := qqCandAlbumName(c.album, func() string { return lookupAlbum(c.mid) })
		sc := albumScore(candAlbum, album)
		if sc == 0 && !c.exact {
			continue // 专辑对不上、标题也非精确同名 → 不够格参与本轮选择
		}
		// 标题精确同名优先于专辑分(与 albumScore 的 exact>loose 分层同一原则):避免
		// 同专辑里一首标题超串/子串的非规范版(live/伴奏等)靠专辑分打平甚至反超真正
		// 同名曲目——历史上这类打分边界条件已经在 albumScore 上出过一次真实 bug。
		// 优先级:标题精确同名 > 专辑分 > 署名恰好同一组人。最后一档只在前两项都打平时
		// 起作用,专门区分同名同专辑的独唱/合唱两条,见 qqCreditSetEqual。
		creditEq := qqCreditSetEqual(c.artist, artist)
		// 自报曲长对不上(>12%)的排到所有对得上的后面,精确同名/专辑分/署名只在同一组内部再比,理由见 match.go sourceDurationFits。
		fits := sourceDurationFits(durationSecs, c.interval)
		better := !haveBest ||
			(fits && !bestFits) ||
			(fits == bestFits && ((c.sameNumber && !bestSameNumber) ||
				(c.sameNumber == bestSameNumber && ((c.exact && !bestExact) ||
					(c.exact == bestExact && sc > bestScore) ||
					(c.exact == bestExact && sc == bestScore && creditEq && !bestCreditEq)))))
		if better {
			best = c
			best.album = candAlbum // 自带为空时这里装的是刚查到的那个,别丢回去
			haveBest, bestScore, bestSameNumber, bestExact, bestCreditEq, bestFits = true, sc, c.sameNumber, c.exact, creditEq, fits
		}
	}
	return best, haveBest, bestScore
}

func qqPickCandidate(cands []qqCand, artist string, durationSecs float64) (qqCand, bool) {
	var best qqCand
	haveBest, bestRank := false, -1
	for _, c := range cands {
		rank := 0
		if qqCreditSetEqual(c.artist, artist) {
			rank++
		}
		if c.exact {
			rank += 2
		}
		if c.sameNumber {
			rank += 4
		}
		// 自报曲长对得上的一组整体压在对不上的一组之上(见 sourceDurationFits)。
		if sourceDurationFits(durationSecs, c.interval) {
			rank += 8
		}
		if !haveBest || rank > bestRank {
			best, haveBest, bestRank = c, true, rank
		}
	}
	return best, haveBest
}

// resolveQQMusicMatch finds the QQ Music song for a track. smartbox
// yields a real songmid, so the link opens the actual song on both desktop
// (y.qq.com/n/ryqq/songDetail) and the i.y.qq.com mobile player — a search
// link, by contrast, redirects mobile users to a useless QQ landing page.
// When the album is known, the top few candidates are enriched with their
// album name and the best albumScore wins, avoiding same-song-wrong-album
// compilations. Leaves url empty (→ caller uses a search link) only when
// nothing plausibly matches; never a confidently-wrong song.
func resolveQQMusicMatch(ctx context.Context, artist, title, album string, durationSecs float64) qqMusicMatch {
	m, items := resolveQQMusicMatchFromSearch(ctx, artist, title, album, durationSecs)
	if m.url != "" {
		m.searchItems = items
	}
	return m
}

// resolveQQMusicMatchFromSearch 是 resolveQQMusicMatch 的本体,另外交回歌名维度搜回来的全部结果。
func resolveQQMusicMatchFromSearch(ctx context.Context, artist, title, album string, durationSecs float64) (qqMusicMatch, []qqSearchItem) {
	items, titleDegraded := qqSearchSongs(ctx, qqSearchQueries(artist, title), title)
	if len(items) == 0 {
		// 歌手名跨平台不一致时,退一步只按标题再搜(同样要带上去括号的那一版)
		var degraded bool
		items, degraded = qqSearchSongs(ctx, searchTitleVariants(title), title)
		titleDegraded = titleDegraded || degraded
	}
	// strict 档用 artistMatches(要求逗号/&等分隔的每一段都精确相等);strict 一无所获时放宽成 looseArtistContains 重试 —— 但绝不完全
	// 跳过校验:完全不查歌手会让标题撞上、歌手完全不相干的翻唱/仿冒账号蒙混过关、链接指向错误的人(同 match.go artistMatches 注释)。
	if lyricSearchItemsTap != nil {
		lyricSearchItemsTap("qq", artist, title, album, durationSecs, items)
	}
	cands := qqGateCandidates(ctx, items, artist, title, album, durationSecs)
	if len(cands) == 0 {
		// 本地歌名带「 - 宣传语」时 QQ 的搜索常被尾段带偏(只回这位歌手的热门歌),去掉尾段再搜一次。
		if head := dashTailHead(title); head != "" {
			more, degraded := qqSearchSongs(ctx, qqSearchQueries(artist, head), head)
			titleDegraded = titleDegraded || degraded
			items = qqMergeSearchItems(items, more)
			cands = qqGateCandidates(ctx, items, artist, title, album, durationSecs)
		}
	}
	if len(cands) == 0 {
		// 歌名维度一无所获 → 专辑维度还有机会(标题带括号时 smartbox 恒 0 条;命中不了
		// 就照旧返回零值,上层退搜索链接,绝不给错歌)。零值本来就不进缓存,degraded
		// 信号在这条路径上不用管。
		m, _ := resolveQQMatchViaAlbum(ctx, artist, title, album)
		return m, items
	}
	// 有专辑名 → 给前几条补专辑、按 albumScore 去重。采集器一首歌只解析一次,
	// 频次低;补专辑失败(反爬/超时)时降级到按名字选,不影响出具体歌链接。
	viaAlbumDegraded := false // 专辑路线曾网络失败 → 本函数所有回落出口都要打 unreliable
	if album != "" {
		best, haveBest, bestScore := qqPickCandidateWithAlbum(cands, artist, album, durationSecs, func(mid string) string { return qqSongAlbum(ctx, mid) })
		if haveBest && bestScore > 0 {
			return qqMatchFromCand(best, titleDegraded), items
		}
		// 歌名维度找到了条目但**专辑证据为零**(smartbox 只回热门录音室版是常态——
		// 周杰伦《龙拳 (Live)》案:它对 "周杰伦 龙拳" 恒只回八度空间那一条,The One 演唱会的
		// Live 版根本不在联想结果里)→ 先试专辑维度,能以专辑为锚找到对版就用它。
		var viaAlbum qqMusicMatch
		viaAlbum, viaAlbumDegraded = resolveQQMatchViaAlbum(ctx, artist, title, album)
		if viaAlbum.url != "" {
			return viaAlbum, items
		}
		// 专辑维度也没有 → 回落到原有行为(标题精确同名但专辑对不上的那条)。专辑路线是
		// 因网络失败(而非"确定没有")空手而回时,给回落结果打 unreliable,不让它进缓存。
		if haveBest {
			return qqMatchFromCand(best, viaAlbumDegraded || titleDegraded), items
		}
	}
	// 无专辑 / 补专辑没命中 → 精确同名优先,否则第一条(smartbox 首条通常是规范版)。
	// 这两个出口同样可能是专辑路线网络失败后的回落(龙拳案的录音室候选 exact=false、
	// 专辑分 0,bestMid 一直是空,实际就落在 cands[0] 这里),unreliable 一并带上。
	// album/interval:client_search_cp 路线在搜索结果里就带着,由 qqMatchFromCand 原样
	// 透传——专辑名喂给打分的 versionTagsMismatch / 候选弹窗展示,时长喂给
	// sourceDurationMismatchPenalty,跟专辑维度路线(resolveQQMatchViaAlbum)填 interval
	// 是同一个字段、同一套语义。smartbox 兜底路线两者都是零值,行为与改造前一致。
	c, ok := qqPickCandidate(cands, artist, durationSecs)
	if !ok {
		return qqMusicMatch{}, items
	}
	return qqMatchFromCand(c, viaAlbumDegraded || titleDegraded), items
}

// ---- 专辑维度检索路线 ----
//
// smartbox 是**前缀联想**不是搜索——对
// "周杰伦 龙拳" 恒只回八度空间录音室版那一条,加词("周杰伦 龙拳 Live")、带括号都直接
// 0 条;而 QQ 给现场专辑曲目起名**不带 (Live)**(The One 演唱会里就叫"龙拳"),live 身份
// 只在专辑名上。也就是说歌名维度**永远**够不到现场专辑曲目,必须以专辑为锚:
// smartbox 的 album 分类(实测 "周杰伦 The One" 能命中专辑,而带上"周杰伦演唱会"后缀
// 就 0 条——所以查询词要先剥歌手名和现场类通用词)→ GetAlbumSongList 拉曲目单
// (musicu.fcg 未登录可用,实测)→ 按标题闸挑曲目。
//
// 这条路线只在歌名维度**拿不出专辑证据**时启用(见 resolveQQMusicMatch 里的调用点),
// 三道身份闸:专辑歌手 looseContains、albumScore≥1、曲目 lyricTitleAccepted 且最优
// 档位内唯一——宁可空手而归回落旧行为,不给错歌。

var (
	qqAlbumSongsMu    sync.Mutex
	qqAlbumSongsCache = map[string][]qqAlbumSong{}
)

type qqAlbumSong struct {
	mid, name, singer string
	singers           []string // 全部歌手;singer 是其中第一位
	interval          float64  // 官方时长,秒
}

// qqAlbumSongs 拉一张专辑的曲目单(mid/曲名/歌手/时长),按 albumMid 缓存。
// num=100:够覆盖演唱会专辑的常见规模(The One 20 首、地表最强 30+),真超过也只是
// 尾部曲目挑不到,不会挑错。error 非 nil = 网络层失败(区分"确定没有",同 qqSmartboxAlbums)。
func qqAlbumSongs(ctx context.Context, albumMid string) ([]qqAlbumSong, error) {
	if albumMid == "" {
		return nil, nil
	}
	qqAlbumSongsMu.Lock()
	if v, ok := qqAlbumSongsCache[albumMid]; ok {
		qqAlbumSongsMu.Unlock()
		return v, nil
	}
	qqAlbumSongsMu.Unlock()
	data, err := qqMusicuPost(ctx, "GetAlbumSongList", "music.musichallAlbum.AlbumSongList", map[string]any{
		"albumMid": albumMid, "begin": 0, "num": 100, "order": 2,
	}, qqCommBase)
	if err != nil {
		// 客户端网关没拿到:退到网页版专辑接口,同一份曲目单。
		songs, werr := qqAlbumSongsWeb(ctx, albumMid)
		if werr != nil {
			return nil, err
		}
		if len(songs) > 0 {
			qqAlbumSongsMu.Lock()
			qqAlbumSongsCache[albumMid] = songs
			qqAlbumSongsMu.Unlock()
		}
		return songs, nil
	}
	var out struct {
		SongList []struct {
			SongInfo struct {
				Mid      string  `json:"mid"`
				Name     string  `json:"name"`
				Interval float64 `json:"interval"`
				Singer   []struct {
					Name string `json:"name"`
				} `json:"singer"`
			} `json:"songInfo"`
		} `json:"songList"`
	}
	if err := json.Unmarshal(data, &out); err != nil {
		return nil, err
	}
	songs := make([]qqAlbumSong, 0, len(out.SongList))
	for _, s := range out.SongList {
		si := s.SongInfo
		if si.Mid == "" || si.Name == "" {
			continue
		}
		singer := ""
		if len(si.Singer) > 0 {
			singer = si.Singer[0].Name
		}
		var singers []string
		for _, sg := range si.Singer {
			if sg.Name != "" {
				singers = append(singers, sg.Name)
			}
		}
		songs = append(songs, qqAlbumSong{mid: si.Mid, name: si.Name, singer: singer, singers: singers, interval: si.Interval})
	}
	if len(songs) > 0 {
		qqAlbumSongsMu.Lock()
		qqAlbumSongsCache[albumMid] = songs
		qqAlbumSongsMu.Unlock()
	}
	return songs, nil
}

// qqAlbumIdentityQuery:本地专辑名剥掉括号段、歌手名和 live 类通用词之后的"身份串",
// 给 smartbox 的 album 分类当查询词。实测:本地标签"The One 周杰伦演唱会",
// 查 "周杰伦 The One 周杰伦演唱会"/"The One 演唱会" 都是 0 条,查 "周杰伦 The One" 命中
// ——smartbox 对多余的词零容忍,必须把非身份成分全剥掉。统一转小写+简体:查询对大小写
// 不敏感,而 ToLower 后再做子串定位不会有字节错位。
func qqAlbumIdentityQuery(artist, album string) string {
	s := strings.ToLower(toSimplified(stripParens(album)))
	if a := strings.ToLower(strings.TrimSpace(toSimplified(artist))); a != "" {
		s = strings.ReplaceAll(s, a, " ")
	}
	for _, m := range cjkLiveAlbumMarkers {
		s = strings.ReplaceAll(s, m, " ")
	}
	var out []string
	for _, f := range strings.Fields(s) {
		if liveAlbumMarkerTokens[f] {
			continue
		}
		out = append(out, f)
	}
	return strings.Join(out, " ")
}

// pickQQAlbumTrack 从一张专辑的曲目单里挑出"就是本地这首歌"的那一条。抽成纯函数是为了让单测能直接拿真实专辑数据钉住整段判定:
// 内联在需要联网的 resolveQQMatchViaAlbum 里时,"并列一律放弃"那类规则改坏了也没有测试会红。
//
// album 是本地专辑名、qqAlbum 是这张 QQ 专辑的名字,给版本偏好用:过了歌名闸和歌手闸的曲目里有版本限定词对得上的
// (忽略语种标记),就只在这些里挑,同 qqPreferVersionMatch。
//
// 第二个返回值 false = 没挑出来,调用方照旧放弃整条专辑路线。
func pickQQAlbumTrack(songs []qqAlbumSong, artist, title, album, qqAlbum string) (qqAlbumSong, bool) {
	const (
		tierSameNumber = iota
		tierExact
		tierStripped
		tierAccepted
	)
	type qqTieredAlbumSong struct {
		song qqAlbumSong
		tier int
	}
	var matched []qqTieredAlbumSong
	st := normLoose(stripParens(title))
	for _, s := range songs {
		if !lyricTitleAccepted(s.name, title) {
			continue
		}
		if s.singer != "" && !qqArtistOK(false, s.singer, artist) {
			continue
		}
		tier := tierAccepted
		switch {
		case lyricTitleSameNumber(s.name, title):
			tier = tierSameNumber
		case lyricTitleSameName(s.name, title):
			tier = tierExact
		case normLoose(stripParens(s.name)) == st:
			tier = tierStripped
		}
		matched = append(matched, qqTieredAlbumSong{song: s, tier: tier})
	}
	var versionOK []qqTieredAlbumSong
	for _, m := range matched {
		if !versionTagsMismatchIgnoringLanguage(title, album, m.song.name, qqAlbum, true) {
			versionOK = append(versionOK, m)
		}
	}
	if len(versionOK) > 0 {
		matched = versionOK
	}
	best := -1
	for _, m := range matched {
		if best == -1 || m.tier < best {
			best = m.tier
		}
	}
	if best == -1 {
		return qqAlbumSong{}, false
	}
	var tied []qqAlbumSong
	for _, m := range matched {
		if m.tier == best {
			tied = append(tied, m.song)
		}
	}
	if len(tied) > 1 && !qqAlbumTiedSongsAreSameTrack(tied) {
		return qqAlbumSong{}, false
	}
	return tied[0], true
}

// qqSameTrackDurationSpreadSecs 是"并列的这几条算不算同一首歌"的时长容差。
//
// 10 秒的来路:裘德《离开银色荒原》在 QQ 上整张上架了两遍,同一首歌的两条时长实测差
// 0~7 秒(不同母带的首尾静音长度不同)。取 10 秒既盖得住这类重复上架,又拦得住"两场
// 不同的现场演出恰好同名"——那种差距通常在几十秒以上。
const qqSameTrackDurationSpreadSecs = 10

// qqAlbumTiedSongsAreSameTrack 判断"最优档位里并列的这几条,是不是同一首歌被列了多遍"。
//
// 判据三条全要满足:归一化同名、归一化同歌手、时长跨度不超过 qqSameTrackDurationSpreadSecs。
// 任一条不满足就返回 false,调用方照旧放弃整条专辑路线(宁可空手而归,不给错歌)。
//
// 时长缺失(interval<=0)一律返回 false —— 核不了就不能认。这不是"缺失当通过"的地方:
// 这个函数的全部价值就在于用时长把"重复上架"和"真·不同版本"分开,没有时长等于没有判据。
//
// 残留风险写明白:同一张专辑里两条同名、同歌手、时长只差几秒、却**真的是不同录音**的
// 曲目,会被判成同一首并取第一条。对歌词而言这没有代价(同一首歌的词一样);对"QQ音乐
// 链接"而言是可能指到另一个版本,量级可控,换来的是整张重复上架专辑的歌词不再全军覆没。
func qqAlbumTiedSongsAreSameTrack(tied []qqAlbumSong) bool {
	if len(tied) == 0 {
		return false
	}
	first := tied[0]
	if first.interval <= 0 {
		return false
	}
	minD, maxD := first.interval, first.interval
	for _, s := range tied[1:] {
		if normLoose(s.name) != normLoose(first.name) {
			return false
		}
		if normLoose(s.singer) != normLoose(first.singer) {
			return false
		}
		if s.interval <= 0 {
			return false
		}
		if s.interval < minD {
			minD = s.interval
		}
		if s.interval > maxD {
			maxD = s.interval
		}
	}
	return maxD-minD <= qqSameTrackDurationSpreadSecs
}

// resolveQQMatchViaAlbum 是专辑维度的兜底解析,启用条件与身份闸见上面的路线注释。
//
// 第二个返回值 degraded:路上发生过**网络层失败**(超时/限流/解码失败),"没找到"这个
// 结论不可信——调用方拿它决定回落结果要不要进 qqURLCache(对抗性复核抓出的真实毒化
// 时序:一次 6s 超时 → 零值 → 回落录音室版被按 artist|title|album 永久正缓存,本进程
// 后续所有重搜/自愈全部命中毒化条目,恰好把这条路线要修的 bug 原样钉回去)。
func resolveQQMatchViaAlbum(ctx context.Context, artist, title, album string) (m qqMusicMatch, degraded bool) {
	if album == "" || title == "" {
		return qqMusicMatch{}, false
	}
	// 检索词和身份词用去掉 Apple「 - Single」「 - EP」后缀的专辑名(smartbox 对带后缀的查询一条都不回);去掉后跟歌名相同的
	// 是单曲,这张「专辑」就是这首歌,按专辑找不出歌名维度找不到的东西,整条不走。打分用的专辑名(albumScore)不变。
	// 见 09 章决策 419。
	albumQ := trimSingleOrEPSuffix(album)
	if n := normLoose(albumQ); n == normLoose(title) || n == normLoose(stripParens(title)) {
		return qqMusicMatch{}, false
	}
	// 本地专辑剥掉歌手名和 live 类通用词后**必须还有身份词**,否则整条路线放弃:
	// "陈奕迅演唱会"这类粗糙标签剥完是空串,查询词会退化成裸歌手名、闸门也无从核验身份
	// ——与 liveAlbumIdentityConflict 第③门"全是通用词的一边等于没有做身份声明"同理。
	localIdentity := albumIdentityTokens(artist, albumQ)
	if len(localIdentity) == 0 {
		return qqMusicMatch{}, false
	}
	// 整条路线一个总预算:最坏形态(每个查询变体都撞 6s 超时 + musicu 8s)会把 qq
	// goroutine 拖到 ~26s,连锁让 amll 源(阻塞等 qqID)一起缺席 20s 截止。正常网络下
	// 每次请求几十 ms,10s 预算只裁撑满超时的病态路径,不裁正常路径。
	ctx, cancel := withCancelAfter(ctx, 10*time.Second)
	defer cancel()
	// 查询变体从"信息最全"到"最剥"排——跟 searchTitleVariants 同一哲学:先带原样(剥括号),
	// 不行再剥身份外的词。每个变体一次请求,第一个产出**过闸专辑**的变体胜出。
	var queries []string
	seen := map[string]bool{}
	addQ := func(q string) {
		q = strings.TrimSpace(q)
		if q == "" || seen[q] {
			return
		}
		seen[q] = true
		queries = append(queries, q)
	}
	identity := qqAlbumIdentityQuery(artist, albumQ)
	addQ(artist + " " + stripParens(albumQ))
	if identity != "" {
		addQ(artist + " " + identity)
		addQ(identity)
	}
	var bestAlbum qqSmartboxItem
	bestScore := 0
	for _, q := range queries {
		items, err := qqSmartboxAlbums(ctx, q)
		if err != nil {
			degraded = true
		}
		for _, it := range items {
			if it.Mid == "" || !qqArtistOK(false, it.Singer, artist) {
				continue
			}
			// 两道专辑闸都要过:albumScore≥1(词元亲和)+ **身份词**有交集。albumScore
			// 的词元集不剥歌手名和 live/tour/演唱会类通用词,单靠它,"Jay Chou The One
			// Concert"和"Jay Chou The Invincible Concert"共享 {jay,chou,concert} 也能
			// 过闸——身份词交集(剥完通用词后)把这类"同歌手另一场演出"拦在检索层,
			// 跟打分层 liveAlbumIdentityConflict 的判据同源。
			sc := albumScore(it.Name, album)
			if sc == 0 {
				continue
			}
			candIdentity := albumIdentityTokens(artist, it.Name)
			shared := false
			for t := range candIdentity {
				if localIdentity[t] {
					shared = true
					break
				}
			}
			if !shared {
				continue
			}
			if sc > bestScore {
				bestAlbum, bestScore = it, sc
			}
		}
		if bestScore > 0 {
			break
		}
	}
	if bestScore == 0 {
		return qqMusicMatch{}, degraded
	}
	songs, err := qqAlbumSongs(ctx, bestAlbum.Mid)
	if err != nil {
		degraded = true
	}
	// 曲目挑选:lyricTitleAccepted 是门,门内分两档——归一化精确同名 > 剥括号后相等(QQ 的
	// 现场专辑曲目不带"(Live)",本地标题剥掉括号才对得上)。
	// 曲目自带 singer 时再核一遍歌手(合辑/拼盘专辑里同名曲可能是别人唱的);为空不拦
	// (元数据缺失不是反面证据)。
	//
	// 最优档位里并列多条时不一律放弃:同一张专辑在 QQ 上可能被整个上架两遍(两个母带,同一首歌两条,时长差几秒),一律放弃
	// 会把这张专辑每一首的词都挡在外面,而那两条是同一首歌,拿哪条的词都对(两条 mid 取回的歌词逐字节相同)。
	// 放宽的边界见 qqAlbumTiedSongsAreSameTrack:只有并列各条"同名 + 同歌手 + 时长几乎相同"才认定是同一首歌被列了多遍、取第一条;
	// 时长差得多(真·不同版本,比如两场不同的现场)照旧放弃。
	picked, ok := pickQQAlbumTrack(songs, artist, title, album, bestAlbum.Name)
	if !ok {
		return qqMusicMatch{}, degraded
	}
	return qqMusicMatch{
		url: qqSongURL(picked.mid), title: picked.name, artist: picked.singer,
		album: bestAlbum.Name, interval: picked.interval,
	}, degraded
}

func qqSongURL(mid string) string {
	if mid == "" {
		return ""
	}
	return "https://y.qq.com/n/ryqq/songDetail/" + mid
}

// qqMidFromURL pulls the songmid out of a QQ song-detail URL
// (y.qq.com/n/ryqq/songDetail/<mid>); "" for the search-link fallback.
func qqMidFromURL(u string) string {
	const marker = "/songDetail/"
	i := strings.Index(u, marker)
	if i < 0 {
		return ""
	}
	mid := u[i+len(marker):]
	if j := strings.IndexAny(mid, "/?#"); j >= 0 {
		mid = mid[:j]
	}
	return mid
}

var (
	qqLyricMu    sync.Mutex
	qqLyricCache = newLyricResultCache[qqLyricResult]()
)

// qqLyricResult 把"整行歌词"和"这首歌是纯音乐"分开带出来。QQ 对纯音乐曲目回的是单行占位
// `[00:00:00]此歌曲为没有填词的纯音乐,请您欣赏`,resolveQQLyric 末尾那道 isTimedLRC(要求 ≥3 行带戳)会把它判成"不是歌词",
// 信号得在那之前单独带出来,否则这类曲目会落在「无歌词」而不是「纯音乐」,还要被 needsLyricsFirstFill 按退避白搜。
type qqLyricResult struct {
	lrc          string
	instrumental bool
	// trackFoundNoLyrics:QQ 曲库里有这首歌(mid 已经匹配上了,能走到这里就说明命中),
	// 但取词接口**正经回了响应、正文却是空的** —— 平台上还没有歌词文本。
	// 语义与判据上的注意事项跟 neteaseInfo.TrackFoundNoLyrics 完全一致(尤其是"跟
	// instrumental 是两个不同的结论"以及"请求失败不算"),见那边的头注。
	//
	// 实测形态(Iris / OLORUNNS):fcg_query_lyric_new.fcg 回 HTTP 200 + body
	// {"retcode":-1901,"code":-1901,"subcode":-1901},lyric 字段压根不存在 → 空串。
	trackFoundNoLyrics bool
	// plain:接口答的是不带时间戳的歌词时,理好的正文(untimedLyricsText),只给 plainOnly 用(见 qqPlainLyric)。
	plain string
}

// qqLyric 取一个 songmid 的 QQ 音乐整行歌词(网易云没有这首时的兜底,两边曲库不同)。按 mid 缓存:拿到了东西的(带时间戳的
// 歌词、纯音乐结论或纯文本)进 qqLyricCache;问成了、这首没有词的进 qqLyricNoneCache(qqLyricCacheTTL 后作废,QQ 补了词
// 最多晚这么久看到)。没问成的不缓存。
func qqLyric(ctx context.Context, mid string) qqLyricResult {
	if mid == "" {
		return qqLyricResult{}
	}
	qqLyricMu.Lock()
	if v, ok := qqLyricCache.get(mid); ok {
		qqLyricMu.Unlock()
		return v
	}
	qqLyricMu.Unlock()
	if v, ok := qqLyricNoneCache.get(mid); ok {
		return v
	}
	l, answered := resolveQQLyric(ctx, mid)
	switch {
	case l.lrc != "" || l.instrumental || l.plain != "":
		qqLyricMu.Lock()
		qqLyricCache.put(mid, l)
		qqLyricMu.Unlock()
	case answered:
		qqLyricNoneCache.put(mid, l)
	}
	return l
}

// resolveQQLyric 的 answered:网页接口或网关有一个答了(含「这首没词」)。
func resolveQQLyric(ctx context.Context, mid string) (qqLyricResult, bool) {
	var res qqLyricResult
	err := qqTryHosts(ctx, qqWebHosts, func(host string) error {
		r, err := resolveQQLyricAt(ctx, host, mid)
		if err == nil {
			res = r
		}
		return err
	})
	if err == nil {
		return res, true
	}
	// 网页接口几个主机都没问成:退到客户端网关取同一份整行歌词。
	return qqMusicuLineLyric(ctx, mid)
}

// qqLyricReplyAnswered:整行歌词接口的应答码是不是「问成了」。两个字段都没带的老形态照旧算问成;
// 带了的只认 0(有)和 -1901(这首没词)。
func qqLyricReplyAnswered(code, retcode *int) bool {
	for _, c := range []*int{code, retcode} {
		if c != nil && *c != 0 && *c != -1901 {
			return false
		}
	}
	return true
}

// resolveQQLyricAt 的 error 非 nil 只表示这次没问成(建请求 / 传输 / 非 200 / 读不出 / 超长 / 不是 JSON),
// 接口正常答了都走 nil。传输层失败原样交回 doHTTPTracked 的错误(qqTryHosts 靠它认断网)。
func resolveQQLyricAt(ctx context.Context, host, mid string) (qqLyricResult, error) {
	u := "https://" + host + "/lyric/fcgi-bin/fcg_query_lyric_new.fcg?format=json&nobase64=1&g_tk=5381&songmid=" + neturl.QueryEscape(mid)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return qqLyricResult{}, errQQNotReached
	}
	req.Header.Set("Referer", "https://y.qq.com/") // 反爬要求带 y.qq.com 来源
	req.Header.Set("User-Agent", qqUA)
	resp, err := doHTTPTracked(lyricHTTPClient(qqHTTPTimeout), req)
	if err != nil {
		return qqLyricResult{}, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return qqLyricResult{}, errQQNotReached
	}
	// 上限跟 QQ 别的接口一样(qqResponseMaxBytes);多读一个字节认出超长,截断的 JSON 解不开,不悄悄当没问成。
	raw, err := readLyricSourceBody(req, resp, qqResponseMaxBytes+1)
	if err != nil {
		return qqLyricResult{}, errQQNotReached
	}
	if len(raw) > qqResponseMaxBytes {
		log.Printf("qq: line lyric answer for %s from %s is over %d bytes, treating it as not reached", mid, host, qqResponseMaxBytes)
		return qqLyricResult{}, errQQNotReached
	}
	// 响应可能被 jsonp 包裹(MusicJsonCallback({...}))：截第一个 { 到最后一个 }。
	s := string(raw)
	i, j := strings.IndexByte(s, '{'), strings.LastIndexByte(s, '}')
	if i < 0 || j <= i {
		return qqLyricResult{}, errQQNotReached
	}
	var out struct {
		Lyric   string `json:"lyric"`
		Code    *int   `json:"code"`
		Retcode *int   `json:"retcode"`
	}
	if err := json.Unmarshal([]byte(s[i:j+1]), &out); err != nil {
		return qqLyricResult{}, errQQNotReached
	}
	// 答了、但不是「有」(0)或「这首没词」(-1901,实测):风控 / 参数错这类拒绝同样是 HTTP 200 + 合法 JSON,
	// 不当成「这首没词」—— 那样既不换主机、不退到 musicu,还被下游算成「QQ 已应答」,现存那份 QQ 歌词的
	// 基准分跟着变成 0。
	if !qqLyricReplyAnswered(out.Code, out.Retcode) {
		qqReportRejected(req.URL)
		return qqLyricResult{}, errQQNotReached
	}
	qqReportAccepted(req.URL)
	// 顺序要紧:占位判定必须在 isTimedLRC **之前**。QQ 的纯音乐占位只有一行带戳,
	// 过不了"≥3 行且过半"那道门槛,先过 isTimedLRC 的话这个明确结论就被当成"没歌词"扔掉了。
	if isInstrumentalPlaceholderLyric(out.Lyric) {
		return qqLyricResult{instrumental: true}, nil
	}
	// 带时间戳、却只有署名的一份照旧交出去(打分层判 rejectCreditOnly),同时记「有曲无词」,跟网易云同一把尺子。
	if l := out.Lyric; isTimedLRC(l) {
		return qqLyricResult{lrc: l, trackFoundNoLyrics: isCreditOnlyLRC(l)}, nil
	}
	// 走到这里只剩两种:没有真正的歌词正文(空串,或只有几行署名占位),或者有词但不带
	// 时间戳(正文理好交给 plain)。只有前者算 trackFoundNoLyrics —— 判据用 isCreditOnlyLRC 跟网易云那路
	// 同一把尺子(为什么不是 `== ""`、也不是 `!isTimedLRC`,见 netease.go 里那条判据的
	// 完整注释)。QQ 这边实测到的是 `{"retcode":-1901}` 不带 lyric 字段 → 空串这一支,
	// 但署名占位那一支同样得认:两家平台的"没有词"长什么样不该由这里各猜一套。
	//
	// 上面每一条带 errQQNotReached 的 return 都是**请求失败**路径(建请求/传输/非 200/读不出
	// body/不是 JSON),那些一律不算,否则就是把网络问题报成"这首歌没词"。
	return qqLyricResult{trackFoundNoLyrics: isCreditOnlyLRC(out.Lyric), plain: untimedLyricsText(out.Lyric)}, nil
}

// ---- QQ音乐逐字(QRC)歌词 ----
//
// resolveQQLyric 用的旧接口(fcg_query_lyric_new.fcg)只有整行歌词。QQ 音乐真正的逐字
// 接口是 musicu.fcg 的 GetPlayLyricInfo,跟上面这套 c.y.qq.com REST 接口是完全不同的
// 一套 API 家族(JSON-RPC 风格,comm+request 外壳),需要:①先建一个匿名 session(不需要
// 登录);②数字型 songID(不是到处传的 mid 字符串,复用 fcg_play_single_song.fcg 这个
// 已经在用的单曲详情接口额外取一下);③响应内容是 3DES 加密+zlib压缩的 XML,解出来的
// LyricContent 属性里才是真正的逐字歌词正文。密钥/算法已用真实歌曲验证解密成功。

type qqSessionInfo struct {
	uid    string
	sid    string
	userip string
}

var (
	qqSessionMu  sync.Mutex
	qqSessionVal qqSessionInfo
	// qqSessionAt:qqSessionVal 是什么时候拿到的;qqSessionFailedAt:上一次没拿到是什么时候(零值 = 没失败过)。
	qqSessionAt, qqSessionFailedAt time.Time
)

var qqCommBase = map[string]any{
	"ct": 11, "cv": "1003006", "v": "1003006",
	"os_ver":    "15",
	"phonetype": "24122RKC7C",
	"rom":       "Redmi/miro/miro:15/AE3A.240806.005/OS2.0.105.0.VOMCNXM:user/release-keys",
	"tmeAppID":  "qqmusiclight",
	"nettype":   "NETWORK_WIFI",
	"udid":      "0",
}

func qqComm(sess qqSessionInfo) map[string]any {
	comm := make(map[string]any, len(qqCommBase)+3)
	for k, v := range qqCommBase {
		comm[k] = v
	}
	comm["uid"], comm["sid"], comm["userip"] = sess.uid, sess.sid, sess.userip
	return comm
}

// qqMusicuPost POSTs a JSON-RPC-style request to musicu.fcg (QQ 音乐 App 内部接口,
// 跟 c.y.qq.com 那套完全独立)。返回 request.data 的原始 JSON,调用方各自解码成自己
// 关心的形状,不用一个万能 map 应付所有响应。
func qqMusicuPost(ctx context.Context, method, module string, param any, comm map[string]any) (json.RawMessage, error) {
	reqBody := struct {
		Comm    map[string]any `json:"comm"`
		Request struct {
			Method string `json:"method"`
			Module string `json:"module"`
			Param  any    `json:"param"`
		} `json:"request"`
	}{Comm: comm}
	reqBody.Request.Method = method
	reqBody.Request.Module = module
	reqBody.Request.Param = param
	raw, err := json.Marshal(reqBody)
	if err != nil {
		return nil, err
	}
	var data json.RawMessage
	var apiErr error
	err = qqTryHosts(ctx, qqMusicuHosts, func(host string) error {
		d, answered, err := qqMusicuPostAt(ctx, host, raw)
		if !answered {
			return err
		}
		data, apiErr = d, err
		return nil
	})
	if err != nil {
		return nil, err
	}
	return data, apiErr
}

// qqMusicuPostAt 发到一个网关主机。answered=false 是没问成(传输 / 非 200 / 解不开),调用方换下一个
// 主机;answered=true 时网关答了,err 非 nil 是它回的业务错误码(比如查无此歌),换主机也是同一个答案。
func qqMusicuPostAt(ctx context.Context, host string, raw []byte) (data json.RawMessage, answered bool, err error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, "https://"+host+"/cgi-bin/musicu.fcg", bytes.NewReader(raw))
	if err != nil {
		return nil, false, err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Cookie", "tmeLoginType=-1;")
	req.Header.Set("User-Agent", "okhttp/3.14.9")
	resp, err := doHTTPTracked(lyricHTTPClient(qqMusicuTimeout), req)
	if err != nil {
		return nil, false, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, false, fmt.Errorf("status %d", resp.StatusCode)
	}
	var out struct {
		Code    int `json:"code"`
		Request struct {
			Code int             `json:"code"`
			Data json.RawMessage `json:"data"`
		} `json:"request"`
	}
	if err := decodeJudgedLyricSourceJSON(req, resp, qqResponseMaxBytes, &out); err != nil {
		return nil, false, err
	}
	if out.Code != 0 || out.Request.Code != 0 {
		// 查无类(qqMusicuNotFoundCode)算正常答了;别的码是网关拒了这次请求,记进接口熔断、报 qq_rejected。
		if out.Code == 0 && out.Request.Code == qqMusicuNotFoundCode {
			qqReportAccepted(req.URL)
		} else {
			qqReportRejected(req.URL)
		}
		return nil, true, fmt.Errorf("qq musicu api error: code=%d request.code=%d", out.Code, out.Request.Code)
	}
	qqReportAccepted(req.URL)
	return out.Request.Data, true, nil
}

// qqMusicuNotFoundCode:网关对查无此歌回的 request.code(实测,09 章决策 87)。只认这一个是「答了、没有」,别的非 0 码都算拒绝。
const qqMusicuNotFoundCode = 404

// qqEnsureSession 懒加载一个匿名 session,失败就返回零值(调用方据此放弃这次 QRC 尝试)。
//
// 只缓存拿到了的:没拿到就隔 qqSessionRetryAfter 再试,拿到的用满 qqSessionMaxAge 就换一个(sid 会过期)。把「试过了」钉死的话,
// 常驻引擎开机时还没联网、或第一次取 QRC 时那一轮快截止,GetSession 一失败,这个进程之后所有 QQ 的逐字、译文、罗马音都是空的。
//
// 请求用自己的超时,不跟调用方 ctx 的取消走(context.WithoutCancel,值照带):调用方那一轮快截止了,
// 不该把「这个进程拿不到会话」这个结论也带进去。
func qqEnsureSession(ctx context.Context) qqSessionInfo {
	qqSessionMu.Lock()
	defer qqSessionMu.Unlock()
	now := time.Now()
	if qqSessionVal.sid != "" && now.Sub(qqSessionAt) < qqSessionMaxAge {
		return qqSessionVal
	}
	if !qqSessionFailedAt.IsZero() && now.Sub(qqSessionFailedAt) < qqSessionRetryAfter {
		return qqSessionVal // 上一个(可能已过期的)照旧用着,没有就是零值
	}
	sctx, cancel := withCancelAfter(context.WithoutCancel(ctx), qqSessionTimeout)
	defer cancel()
	data, err := qqSessionFetch(sctx)
	if errors.Is(err, errQQRoundOffline) {
		return qqSessionVal // 这一轮判了断网、没发请求,不算拿不到
	}
	if err != nil {
		qqSessionFailedAt = now
		return qqSessionVal
	}
	var out struct {
		Session struct {
			UID    json.Number `json:"uid"`
			SID    string      `json:"sid"`
			UserIP string      `json:"userip"`
		} `json:"session"`
	}
	if err := json.Unmarshal(data, &out); err != nil || out.Session.SID == "" {
		qqSessionFailedAt = now
		return qqSessionVal
	}
	qqSessionVal = qqSessionInfo{uid: out.Session.UID.String(), sid: out.Session.SID, userip: out.Session.UserIP}
	qqSessionAt, qqSessionFailedAt = now, time.Time{}
	return qqSessionVal
}

const (
	qqSessionTimeout    = 6 * time.Second
	qqSessionRetryAfter = 2 * time.Minute
	qqSessionMaxAge     = 6 * time.Hour
)

// qqSessionFetch 可换,只为单测;生产路径永远是这一次 GetSession。
var qqSessionFetch = func(ctx context.Context) ([]byte, error) {
	return qqMusicuPost(ctx, "GetSession", "music.getSession.session", map[string]any{
		"caller": 0, "uid": "0", "vkey": 0,
	}, qqCommBase)
}

type qqSongMeta struct {
	id       int64
	interval float64 // 秒,QQ 音乐官方时长
	// language 是 fcg_play_single_song.fcg 的 language 字段,0=国语/1=粤语
	// (交叉验证过陈奕迅《浮夸》=1/《好久不见》=0、Beyond《海阔天空》=1、周杰伦《稻香》=0、
	// Taylor Swift《Love Story》=5=英语)。其余取值未穷举,qqCanonicalLanguage 一律折算成空,
	// 不外推。
	language int
}

var (
	qqSongMetaMu    sync.Mutex
	qqSongMetaCache = map[string]qqSongMeta{}
)

// qqSongMetaByMid 取 GetPlayLyricInfo 要用的数字型 songID + 官方时长,来自 qqSongDetail。
// qqSongMetaCachedOnly 只读缓存、绝不发请求:给"有就带上、没有就算了"的纯透传字段用,
// 不能让它把歌词主路径拖慢(见 enrich.go 里 qqDur 的调用点)。
func qqSongMetaCachedOnly(mid string) qqSongMeta {
	if mid == "" {
		return qqSongMeta{}
	}
	qqSongMetaMu.Lock()
	defer qqSongMetaMu.Unlock()
	return qqSongMetaCache[mid]
}

func qqSongMetaByMid(ctx context.Context, mid string) qqSongMeta {
	if mid == "" {
		return qqSongMeta{}
	}
	qqSongMetaMu.Lock()
	if v, ok := qqSongMetaCache[mid]; ok {
		qqSongMetaMu.Unlock()
		return v
	}
	qqSongMetaMu.Unlock()
	d, ok := qqSongDetail(ctx, mid)
	if !ok || d.id == 0 {
		return qqSongMeta{}
	}
	return qqSongMeta{id: d.id, interval: d.interval, language: d.language}
}

// qqTrackIDs:这首在 QQ 音乐上的两种 ID 写法 —— songmid,以及单曲详情里的数字 ID。数字 ID 只读缓存
// (qqSongMetaCachedOnly):取逐字歌词、取封面都读过同一份单曲详情,不为它单独发请求;没缓存时只给 songmid。
func qqTrackIDs(mid string) []string {
	if mid == "" {
		return nil
	}
	if id := qqSongMetaCachedOnly(mid).id; id != 0 {
		return []string{mid, strconv.FormatInt(id, 10)}
	}
	return []string{mid}
}

// qqLanguagePureMusic 是 fcg_play_single_song.fcg 的 language 字段里的「纯音乐」。伴奏版也标它,所以只当「没有人声」用,
// 不当「没有歌词」用(见 09 章决策 210)。
const qqLanguagePureMusic = 9

// qqCanonicalLanguage 把单曲详情(fcg_play_single_song.fcg)的 language 数字字段折算成
// lyricCandidate.language 的取值(songLanguageMandarin/songLanguageCantonese),
// 未识别的取值(含未实测过的枚举值)一律返回空串,不外推。
// 没读到详情(meta.id == 0,qqSongMetaCachedOnly 没命中时交的零值)也返回空串:零值的 language 跟「国语」同为 0,
// 别当成接口答的。见 09 章决策 394。
func qqCanonicalLanguage(meta qqSongMeta) string {
	if meta.id == 0 {
		return ""
	}
	switch meta.language {
	case 0:
		return songLanguageMandarin
	case 1:
		return songLanguageCantonese
	default:
		return ""
	}
}

// qrcDESKey 是 QQ 音乐 GetPlayLyricInfo 响应里 lyric 字段(逐字内容)加密用的固定 24
// 字节 3DES 密钥——公开算法(社区已逆向),已用真实歌曲验证解密成功。标准 3DES-EDE3-ECB,
// Go 标准库 crypto/des 直接支持,不用手写 DES。
var qrcDESKey = []byte("!@#)(*$%123ZXC!@!@#)(NHL")

// decryptQRC 对 GetPlayLyricInfo 返回的 hex 编码密文做 3DES-ECB 解密(8 字节一块、块间
// 互不链接) + zlib 解压,得到内层 XML
// (<QrcInfos>...<Lyric_N LyricType="..." LyricContent="...">...)。不能用 Go 标准库
// crypto/des——标准 FIPS-46 DES 解不出合法 zlib 流(先报 zlib: invalid header),QQ 音乐
// 这份密文匹配的是社区逆向出的特定位运算实现(见 des3_qmusic.go 顶部注释),必须用
// qm3DESDecrypt。
func decryptQRC(hexStr string) string {
	raw, err := hex.DecodeString(hexStr)
	if err != nil || len(raw) == 0 || len(raw)%8 != 0 {
		return ""
	}
	dec := qm3DESDecrypt(qrcDESKey, raw)
	if dec == nil {
		return ""
	}
	zr, err := zlib.NewReader(bytes.NewReader(dec))
	if err != nil {
		return ""
	}
	defer zr.Close()
	// 解压后的大小封顶,理由同 decryptKRCBytes。
	out, err := io.ReadAll(io.LimitReader(zr, krcDecompressedMaxBytes+1))
	if err == nil && len(out) > krcDecompressedMaxBytes {
		return ""
	}
	if err != nil {
		return ""
	}
	return string(out)
}

// (?s) 让 . 匹配换行 —— LyricContent 属性值本身是多行文本(内嵌真实的 \n),Go 的 RE2 默认 . 不跨行,不加这个前缀只会匹配到
// 第一行就提前收尾。
//
// `(.*)` 必须是贪婪的、以 `"/>` 收尾,别写成非贪婪的 `(.*?)"`:QQ 不把正文里的字面双引号转义成 &quot;(歌词本身就带引号:
// `And you say "What have I got to lose"`),非贪婪匹配会在第一个引号处收尾,正文被截掉一大半。被截断的 YRC 仍然非空,
// hasWordTiming 判真、打分照拿逐字加权,表现是"标着有逐字,前半段有效果、后面就没了"。
//
// 贪婪匹配到最后一个 `"/>` 是安全的:解密后的 XML 结构是
// `...<Lyric_1 LyricType="1" LyricContent="…正文…"/>\n</LyricInfo>\n</QrcInfos>`,LyricContent 是最后一个属性、
// 后面紧跟自闭合,正文里出现 `"/>` 需要引号紧挨着 `/>`,歌词里不会有。
var qrcContentRegex = regexp.MustCompile(`(?s)LyricContent="(.*)"\s*/>`)

// extractQRCLyricContent 从解密后的 XML 里取出第一轨的 LyricContent 属性值——用正则而非完整
// XML 解析:外层 Lyric_N 标签名是动态的,而且 QQ 不转义正文里的字面双引号(见 qrcContentRegex),标准
// XML 解析器吃不下。先截到下一个 `<Lyric_` 之前再贪婪匹配:有好几轨(LyricCount>1)时,贪婪匹配会一路吞到
// 最后一轨的 `"/>`,第二轨被当成正文一起转换。最后用 html.UnescapeString 反转义 &lt;/&gt;/&amp; 等
// XML 预定义实体,还原成真正的歌词正文。
func extractQRCLyricContent(xmlText string) string {
	start := strings.Index(xmlText, `LyricContent="`)
	if start < 0 {
		return ""
	}
	seg := xmlText[start:]
	if next := strings.Index(seg, "<Lyric_"); next >= 0 {
		seg = seg[:next]
	}
	m := qrcContentRegex.FindStringSubmatch(seg)
	if m == nil {
		return ""
	}
	return html.UnescapeString(m[1])
}

// qrcToYRC 把 QQ QRC 正文转换成 YRCParser(desktop-lyrics)认识的语法。QQ 原生写法是"词(词始ms,词长ms)" —— 词在括号前、只有两个
// 数字;YRC 是"(词始ms,词长ms,flag)词" —— 标记在前、词紧跟其后、3 个数字。这里做的是重排 + 补一个恒为 0 的 flag,行头 [行始,行长]
// 两边格式一致不用动。
//
// 按时间标记的位置切分,不去匹配词文本:用一条把 `(` `)` 排除在外的词文本字符类去匹配的话,歌词里本身带括号的那个词匹配不上,
// 原样留着 QRC 的两数字写法漏进 YRC。后果有两层:① YRCParser 认不出那一段,逐字填色在该位置是坏的;② 它还把前一个空白词条
// 粘住,yrcMergeWhitespaceTokens 切不出来就判「不用改」,那些空格永远归并不掉(现象是"某个字没有读条直接填满")。
//
// 跟同一个文件里的 qrcToLineLRC 对齐:它只删标记、不碰词文本(见 TestQRCToLineLRCKeepsTextParentheses)。词 = 两个标记之间的
// 全部文本,括号、空格、任何字符一视同仁。
func qrcToYRC(qrc string) string {
	if qrc == "" {
		return ""
	}
	lines := strings.Split(qrc, "\n")
	for i, line := range lines {
		head := qrcLineHeadRegex.FindString(line) // "[行始,行长]",没有就是空串
		body := line[len(head):]
		locs := qrcWordTimingRegex.FindAllStringSubmatchIndex(body, -1)
		if len(locs) == 0 {
			continue // 元数据行 / 没有词计时的行原样保留
		}
		var b strings.Builder
		b.WriteString(head)
		prev := 0
		for _, m := range locs {
			// QRC 是"词在前、标记在后",所以这个标记对应的词是它**前面**那段文本。
			b.WriteString("(" + body[m[2]:m[3]] + "," + body[m[4]:m[5]] + ",0)")
			b.WriteString(body[prev:m[0]])
			prev = m[1]
		}
		// 最后一个标记之后的残留:格式正常的 QRC 里没有,异常数据原样带走而不是悄悄丢掉。
		b.WriteString(body[prev:])
		lines[i] = b.String()
	}
	// 纯空白词条在**源头**就归并掉,别留给启动期那道迁移去擦。
	// QRC 把空格作为独立计时条目,空格会占走前一个词的大部分演唱时长,悬浮窗于是"某个字
	// 没有读条直接填满"(见 yrcwhitespace.go 头注)。源头不归并的话每解析一首新歌
	// 就又产生一批,只能靠 migrateYRCWhitespaceTokens 在下次启动时擦,那道迁移永远收敛不了。
	merged, _ := yrcMergeWhitespaceTokens(strings.Join(lines, "\n"))
	return merged
}

// qqQRCResult 是 GetPlayLyricInfo 一次请求带回的三条轨道,都已归一化成 App 侧认识的
// 语法:yrc 是逐字(YRCParser 语法),tr/roma 是逐行 LRC。任何一条拿不到就留空串,三条
// 互不牵连——译文解不出不影响逐字,反之亦然。
//
// kana 是 QRC 正文里那一行 `[kana:…]` 假名标注(原样,含方括号),没有就空串。它跟酷狗
// LRC 里的 `[kana:]` 标签同一个格式(`<单个数字><读音假名>` 序列,读音里夹 `(起始,时长)`),
// App 侧 KanaAnnotation 只从**整行歌词**(lyrics 字段)里找这一行,所以 enrich.go 把它拼到
// QQ 候选的整行歌词开头,而不是留在逐字数据里(留在 YRC 里 App 读不到,还会被 qrcToYRC
// 的词级重排搅乱)。实测(直连接口 8 首):日文歌 6/6 带这一行,且条目覆盖数与
// 旧接口整行歌词里的汉字数(含 々)逐首相等——正好是 KanaAnnotation 的对齐前提;中文歌
// (晴天)与韩文歌(Ditto)没有这一行,不会误标。
//
// line 是同一份 QRC 正文压成的逐行 LRC(qrcToLineLRC),整行接口没给词时顶上(见 qqLineLyric)。没有逐字的歌这里解出来
// 的是整行 LRC(也放进 line)或不带时间戳的歌词(理好放进 plain,见 qqPlainLyric),见 qqApplyDecrypted。
type qqQRCResult struct {
	yrc, tr, roma string
	kana          string
	line          string
	plain         string
	// onDevice:读自 QQ 客户端的本机缓存(qqLocalQRC),不是接口取的。
	onDevice bool
}

// qqLineLyric 决定 QQ 候选的整行歌词:整行接口给了就用它;没给(没问成、说这首没词、只有纯文本)时用 QRC
// 压出来的整行。两份同源,两边都有时行数与逐行时间戳一致,译文照样按时间戳贴得上。整行接口判成纯音乐时
// 不拿 QRC 推翻。见 09 章决策 144。
func qqLineLyric(line qqLyricResult, qrc qqQRCResult) string {
	if line.lrc != "" || line.instrumental {
		return line.lrc
	}
	return qrc.line
}

// qqPlainLyric 是 QQ 只有不带时间戳的歌词时交出去的那份(plainOnly):整行接口给的优先,其次网关 / lyric_download
// 解出来的。有带时间戳的(qqLineLyric 非空)或判成纯音乐时不给。
func qqPlainLyric(line qqLyricResult, qrc qqQRCResult) string {
	if qqLineLyric(line, qrc) != "" || line.instrumental {
		return ""
	}
	if line.plain != "" {
		return line.plain
	}
	return qrc.plain
}

// qqTrackFoundNoLyrics:QQ 这一路能不能报「平台上有这首、没有歌词」。整行接口说没有(lineNoLyrics,含只给了署名)之外,最后
// 交出去的整行(含逐字接口压出来的、纯文本)得是空的或者是一张职员表(lyricsAreCreditsOnly),逐字得是空的:两套接口互不同步,
// 逐字那边拿到了词就是有歌词。只有一两行真词的纯文本照样算有词,所以这里不用 isCreditOnlyLRC。只有头部标签或署名的 QRC
// 不填逐字(qqApplyQRC)。
func qqTrackFoundNoLyrics(lineNoLyrics bool, lyr, yrc string) bool {
	return lineNoLyrics && (lyr == "" || lyricsAreCreditsOnly(lyr)) && yrc == ""
}

// qqQRCLyric 是 qqLyric 的逐字版本 —— 独立发起、独立判定成败,不影响 qqLyric(mid) 现有的整行歌词路径。先问网关 GetPlayLyricInfo,
// 网关没问成时问网页接口 lyric_download.fcg(qqLyricDownload);拿不到就返回零值,不重试(下次 enrich 短 TTL 到期或进程重启自然再试)。
//
// 同一份响应里的 trans(中文译文)/roma(罗马音)两轨一起解:日/韩/英文歌带译文,日/韩带罗马音,中文歌两者皆空;旧接口
// fcg_query_lyric_new 的 trans 字段对这些歌全空,译文只能从这里拿。两轨的格式与清洗规则见下面 qqAuxiliaryLRC 的注释。
func qqQRCLyric(ctx context.Context, mid, artist, title, album string, durationSecs float64) qqQRCResult {
	if mid == "" {
		return qqQRCResult{}
	}
	meta := qqSongMetaByMid(ctx, mid)
	if meta.id == 0 {
		return qqQRCResult{}
	}
	// QQ 客户端放过的歌本机有同一份密文(qqrrcache.go);接口不给罗马音的语种先用它,省一趟请求。
	localFirst := qqLocalLyricsFirst(meta.language)
	if localFirst {
		if res, ok := qqLocalQRC(meta.id); ok {
			return res
		}
	}
	// 联网问成了的(含「答了、没有逐字」)按 mid 进 qqQRCCache,同一首几轮共用;读本机缓存的不进。
	if res, ok := qqQRCCache.get(mid); ok {
		return res
	}
	if res, ok := qqPlayLyricInfo(ctx, meta, artist, title, album, durationSecs); ok {
		qqQRCCache.put(mid, res)
		return res
	}
	// 网关没问成(拿不到匿名会话,或几个主机都没问成):退到网页接口取同一份,见 qqLyricDownload。
	res, answered := qqLyricDownload(ctx, meta.id)
	if answered {
		qqQRCCache.put(mid, res)
	}
	if res != (qqQRCResult{}) || localFirst {
		return res
	}
	res, _ = qqLocalQRC(meta.id)
	return res
}

// qqPlayLyricInfo 走网关 GetPlayLyricInfo 取 QRC / 译文 / 罗马音。ok=false 只表示没问成(没有匿名会话、请求没成、
// 响应解不开);答了(哪怕这首没有逐字)都是 ok=true。
func qqPlayLyricInfo(ctx context.Context, meta qqSongMeta, artist, title, album string, durationSecs float64) (qqQRCResult, bool) {
	sess := qqEnsureSession(ctx)
	if sess.sid == "" {
		return qqQRCResult{}, false
	}
	interval := meta.interval
	if interval <= 0 {
		interval = durationSecs
	}
	param := map[string]any{
		"albumName":  base64.StdEncoding.EncodeToString([]byte(album)),
		"crypt":      1,
		"ct":         19,
		"cv":         2111,
		"interval":   int(interval),
		"lrc_t":      0,
		"qrc":        1,
		"qrc_t":      0,
		"roma":       1,
		"roma_t":     0,
		"singerName": base64.StdEncoding.EncodeToString([]byte(artist)),
		"songID":     meta.id,
		"songName":   base64.StdEncoding.EncodeToString([]byte(title)),
		"trans":      1,
		"trans_t":    0,
		"type":       0,
	}
	data, err := qqMusicuPost(ctx, "GetPlayLyricInfo", "music.musichallSong.PlayLyricInfo", param, qqComm(sess))
	if err != nil {
		return qqQRCResult{}, false
	}
	var out struct {
		Lyric string      `json:"lyric"`
		Trans string      `json:"trans"`
		Roma  string      `json:"roma"`
		QrcT  json.Number `json:"qrc_t"`
		LrcT  json.Number `json:"lrc_t"`
	}
	if err := json.Unmarshal(data, &out); err != nil {
		return qqQRCResult{}, false
	}
	// 译文/罗马音跟逐字互不牵连:逐字这条没过下面 qrc_t/lrc_t 那道闸,两条辅助轨照样接
	// (它们各有自己的 trans_t/roma_t,这里不看——内容解不出自然是空串)。
	res := qqQRCResult{tr: qqAuxiliaryLRC(out.Trans), roma: qqAuxiliaryLRC(out.Roma)}
	if out.Lyric == "" {
		return res, true
	}
	t := out.QrcT.String()
	if t == "" || t == "0" {
		t = out.LrcT.String()
	}
	if t == "" || t == "0" {
		return res, true
	}
	return qqApplyDecrypted(res, decryptQRC(out.Lyric)), true
}

// qqApplyDecrypted 按解开的正文是什么填 res:QRC(内层 XML 里有 LyricContent)→ 逐字、整行、假名;没有逐字的歌是整行
// LRC → line,不带时间戳的歌词 → 理好放进 plain。解不开(空串)原样返回。
func qqApplyDecrypted(res qqQRCResult, decrypted string) qqQRCResult {
	if decrypted == "" {
		return res
	}
	if content := extractQRCLyricContent(decrypted); content != "" {
		return qqApplyQRC(res, content)
	}
	if isTimedLRC(decrypted) {
		res.line = decrypted
		return res
	}
	res.plain = untimedLyricsText(decrypted)
	return res
}

// qqApplyQRC 把解开的 QRC 正文填进 res 的逐字、整行、假名三项。假名标注行单独摘出来给整行歌词用
// (见 qqQRCResult.kana),剩下的才进逐字转换。正文没有一个词计时(只有 [ti:] [ar:] 这类头部标签),或者压成整行后是一张
// 职员表(lyricsAreCreditsOnly:有署名行、署名不少于剩下的行)时逐字、整行都不填:那不是歌词,填了会挡住「有曲无词」的
// 结论(qqTrackFoundNoLyrics),本机缓存那条(qqLocalQRC)也会把它当成命中、不再联网。只有一两行真词、没有署名的照旧填,
// 别换成 isCreditOnlyLRC。
func qqApplyQRC(res qqQRCResult, content string) qqQRCResult {
	res.kana, content = splitQRCKanaLine(content)
	line := qrcToLineLRC(content)
	if !qrcWordTimingRegex.MatchString(content) || lyricsAreCreditsOnly(line) {
		return res
	}
	res.yrc = qrcToYRC(content)
	if isTimedLRC(line) {
		res.line = line
	}
	return res
}

// splitQRCKanaLine 把 QRC 正文里的 `[kana:…]` 行(实测在正文第一行,这里不依赖位置)摘出来:
// 返回该行原样(去首尾空白)与去掉该行之后的正文。没有就返回 ("", 原文)。
func splitQRCKanaLine(content string) (kana, rest string) {
	lines := strings.Split(content, "\n")
	for i, line := range lines {
		trimmed := strings.TrimSpace(line)
		if strings.HasPrefix(trimmed, "[kana:") && strings.HasSuffix(trimmed, "]") {
			return trimmed, strings.Join(append(lines[:i:i], lines[i+1:]...), "\n")
		}
	}
	return "", content
}

// attachKanaLine 把 QQ 的 `[kana:…]` 行拼到整行歌词最前面,给 App 侧 KanaAnnotation 读
// (它在整份 LRC 里找第一行 `[kana:` 开头、`]` 收尾的行,位置不限)。整行歌词本身已经带有
// 这一行(酷狗那种源自带的形态)就不重复拼;任一侧为空原样返回。
func attachKanaLine(lrc, kana string) string {
	if lrc == "" || kana == "" || strings.Contains(lrc, "[kana:") {
		return lrc
	}
	return kana + "\n" + lrc
}

// ---- QQ音乐译文 / 罗马音(GetPlayLyricInfo 的 trans / roma 轨) ----
//
// 两轨跟 lyric 一样是 3DES+zlib 的 hex 密文(同一把 qrcDESKey),解出来的形态实测有两种
// (四首歌直连接口看的):
//   - trans:解出来直接是普通逐行 LRC(**不带** QrcInfos XML 包装),时间戳与旧接口
//     fcg_query_lyric_new 的整行歌词逐行一致([00:01.54]夢ならば 与 [00:01.54]如果只是一场梦),
//     所以能靶到候选的 lyrics 上(App 侧 LyricsSyncEngine 按 700ms 最近邻贴行)。里面夹着
//     三类不是译文的行,必须剔掉:① `//` 占位行(对应标题/词曲署名行,Lemon 3 行、
//     Cruel Summer 8 行)——不剔的话 App 会把「//」当译文贴到那几行上;② 版权声明行
//     `[00:00.00]QQ音乐享有本翻译作品的著作权`(只剔 // 不够——不剔这个的话,这句
//     会被当成标题行的译文显示出来);③ 无时间戳的 `[kana:…]` 假名注音元数据行(跟 [ti:]/[ar:]
//     一起被「只留带时间戳的行」这条规则带走)。
//   - roma:沿用 QRC 的 XML 包装 + 逐字计时(`[1547,1151]yu (1547,223)me (1771,152)…`),
//     而 LyricsRoma 要的是逐行 LRC,所以抠出 LyricContent 后按行把 `[行始,行长]` 换成
//     `[mm:ss.SSS]`、去掉每个词后面的 `(词始,词长)`;有的行只剩计时没有文字
//     (`[0,529](496,33)`,对应署名行)要丢。App 侧 LRCParser 与 match.go 的 lrcTimestampRe
//     都认 1~3 位毫秒,不用改解析器。
// 哪种形态用 hasQRCLineTiming 判:有一行以 `[数字,数字]` 开头就按 QRC 处理(两轨可能是纯
// LRC,也可能沿用 QRC 包装,实测两种形态都见过)。两种都过 isTimedLRC 收口(≥3 行带戳、
// 过半带戳),不够就当没有——跟别的源的译文口径一致。

var (
	qrcLineHeadRegex = regexp.MustCompile(`^\[(\d+),(\d+)\]`)
	// 带捕获组:qrcToLineLRC 只拿它做删除(不读组),qrcToYRC 要用组里的词始/词长。
	qrcWordTimingRegex = regexp.MustCompile(`\((\d+),(\d+)\)`)
)

// qqAuxiliaryLRC 把 GetPlayLyricInfo 的 trans/roma 字段(hex 密文)变成可直接进
// LyricsTr/LyricsRoma 的逐行 LRC;拿不到、解不出、清洗完不够 3 行都返回空串。
func qqAuxiliaryLRC(cipherHex string) string {
	if strings.TrimSpace(cipherHex) == "" {
		return ""
	}
	decrypted := decryptQRC(cipherHex)
	if decrypted == "" {
		return ""
	}
	return qqAuxiliaryPlainToLRC(decrypted)
}

// qqAuxiliaryPlainToLRC 是 qqAuxiliaryLRC 解密之后的那一半,单独拆出来是为了让单测能直接
// 喂明文(密文没有现成的加密器可以造)。
func qqAuxiliaryPlainToLRC(plain string) string {
	if c := extractQRCLyricContent(plain); c != "" {
		plain = c
	}
	var lrc string
	if hasQRCLineTiming(plain) {
		lrc = qrcToLineLRC(plain)
	} else {
		lrc = cleanQQAuxiliaryLRC(plain)
	}
	if !isTimedLRC(lrc) {
		return ""
	}
	return lrc
}

func hasQRCLineTiming(s string) bool {
	for _, line := range strings.Split(s, "\n") {
		if qrcLineHeadRegex.MatchString(strings.TrimSpace(line)) {
			return true
		}
	}
	return false
}

// qrcToLineLRC 把 QRC 逐字正文压成逐行 LRC:行头 [行始ms,行长ms] → [mm:ss.SSS],正文去掉
// 每个词后面的 (词始,词长),多余空白折成单个空格(罗马音是 `yu (1547,223)me (1771,152)`
// 这种词后带空格的写法,去掉计时后正好留下音节间的空格)。只剩计时没有文字的行、`//`
// 占位行、版权声明行丢掉;[offset:] 标签原样保留(App 侧 LRCParser 会应用它);其它元数据
// 行([ti:]/[ar:]/[kana:]…)丢掉。
func qrcToLineLRC(qrc string) string {
	var out []string
	for _, line := range strings.Split(qrc, "\n") {
		line = strings.TrimSpace(line)
		if isLRCOffsetTag(line) {
			out = append(out, line)
			continue
		}
		m := qrcLineHeadRegex.FindStringSubmatch(line)
		if m == nil {
			continue
		}
		startMs, err := strconv.Atoi(m[1])
		if err != nil {
			continue
		}
		text := qrcWordTimingRegex.ReplaceAllString(line[len(m[0]):], "")
		text = strings.Join(strings.Fields(text), " ")
		if text == "" || text == "//" || isTranslationNotice(text) {
			continue
		}
		out = append(out, fmt.Sprintf("[%02d:%02d.%03d]%s", startMs/60000, (startMs/1000)%60, startMs%1000, text))
	}
	return strings.Join(out, "\n")
}

// cleanQQAuxiliaryLRC 处理已经是逐行 LRC 形态的辅助轨:只保留带时间戳、正文非空、不是 `//`
// 占位、不是版权声明的行;[offset:] 标签保留;行本身(含可能的多个时间戳)原样输出。
func cleanQQAuxiliaryLRC(lrc string) string {
	var out []string
	for _, line := range strings.Split(lrc, "\n") {
		trimmed := strings.TrimSpace(line)
		if isLRCOffsetTag(trimmed) {
			out = append(out, trimmed)
			continue
		}
		if !strings.HasPrefix(trimmed, "[") || !lrcTimestampRe.MatchString(trimmed) {
			continue
		}
		text := strings.TrimSpace(lrcTimestampRe.ReplaceAllString(trimmed, ""))
		if text == "" || text == "//" || isTranslationNotice(text) {
			continue
		}
		out = append(out, trimmed)
	}
	return strings.Join(out, "\n")
}

func isLRCOffsetTag(line string) bool {
	return strings.HasPrefix(strings.ToLower(line), "[offset:")
}

// isTranslationNotice 认腾讯系(QQ音乐 / 酷狗)塞在译文轨开头的声明:版权声明「TME享有本翻译作品的著作权」、
// 译者声明「以下歌词翻译由文曲大模型提供」。它们挂在第一句之前的时间戳上,会被贴成标题行或第一句的译文。
//
// 判据是 shared/lyric-notices.json 里 scopes 含 translation 的那几条,App 显示正文时用同一份
// (见 lyricnotices.go);改判据改那份 JSON。QQ 与酷狗两处译文轨出口、存量清洗 stripTranslationNotices 共用这一个入口。
func isTranslationNotice(text string) bool {
	return lyricNoticeMatches(text, true)
}
