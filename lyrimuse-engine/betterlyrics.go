package main

import (
	"bytes"
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"math"
	"net/http"
	neturl "net/url"
	"slices"
	"strconv"
	"strings"
	"time"
)

// betterLyricsLyric 是 Better Lyrics 这一路:只读它公开缓存里已有的 TTML,不带 key;一首歌一次请求,没命中时按
// betterLyricsQueries 换写法再问,最多一共 3 次。
// 接口是 `api.betterlyrics.org/getLyrics`(说明 https://docs.betterlyrics.org),按歌名 / 歌手 / 专辑 / 整秒时长查;
// 缓存键是这四样小写去空白后拼成的串,时长差 2 秒以内也算同一条。缓存里的是 Better Lyrics 扩展取回过的 Apple 格式 TTML
// (`itunes:` 和 `lrc:` 两种命名空间,结构相同),逐字或逐行、带背景人声和词曲作者,不带歌名、歌手、曲长、封面。
//
// 只调 `GET /getLyrics`,不带 `X-API-Key`、不带 `videoId`;不调它代转别家的 `/kugou`、`/qq`,也不调 `/revalidate`、`/override`、
// `/legacy`。应答怎么认:
//   - 200 `{"ttml": …}`:缓存命中,解析交出。
//   - 401(`X-Cache-Status: MISS`):没缓存、不带 key 不给现查,算答了没有;404(缓存说没有词、或负缓存)、422 同样算答了没有。
//   - 429:对方限流,按 Retry-After 退避(歌词源熔断与后台暂停,doHTTPTracked 里统一处理);前台给了不超过
//     lyricSourceShortRetryMax 的 Retry-After 时等一下重发一次。没问成,不进答复缓存。
//   - 403 / 451、200 却是空应答体或网页:被拒(betterlyrics_rejected);200 解不开或没有 ttml:接口变了(betterlyrics_endpoint_changed)。
//   - 5xx、网络:没问成。
//
// 每次应答的 `X-Cache-Status` 记进歌词源统计(noteLyricSourceCacheStatus),`X-RateLimit-Remaining` 到 0 时停后台请求到
// 下一秒(betterLyricsNoteRateLimit)。只在用户在听、在找的轮次里问它(描述符的 Rounds)。条款与取舍见 09 章决策 516。
type betterLyricsResult struct {
	lyrics, yrc, tr, trLang, roma, bg string
	songwriters                       []string
}

func (r betterLyricsResult) empty() bool { return r.lyrics == "" && r.yrc == "" }

const (
	betterLyricsHost    = "api.betterlyrics.org"
	betterLyricsAPIBase = "https://" + betterLyricsHost
)

var (
	// betterLyricsCache:查询 → 取到的词,同一首歌别名轮、重排时不重发。
	betterLyricsCache = newLyricResultCache[betterLyricsResult]()
	// betterLyricsAnswers:请求地址 → 对方的答复(取到的、答了没有的),betterLyricsAnswerTTL 内同一地址不再发。没问成的不存。
	betterLyricsAnswers = newTTLCache[betterLyricsAnswer](betterLyricsAnswerTTL, betterLyricsAnswerMax)
)

const (
	// betterLyricsAnswerTTL:答复存多久。没缓存的歌过一阵可能被扩展用户填上,不能存太久;它自己的 Cache-Control 是 5 分钟。
	betterLyricsAnswerTTL = 30 * time.Minute
	betterLyricsAnswerMax = 512
)

type betterLyricsAnswer struct {
	ttml string
	err  error
}

// betterLyricsProvider 把 betterLyricsLyric 接到 LyricProvider 上。结果的源名由调度填(runLyricProvider)。
type betterLyricsProvider struct{ desc *ProviderDescriptor }

func (p betterLyricsProvider) Descriptor() *ProviderDescriptor { return p.desc }

func (p betterLyricsProvider) Resolve(ctx context.Context, q ProviderQuery, _ RoundEnv) SourceResult {
	r := betterLyricsLyric(ctx, q.Artist, q.SourceTitle, q.Album, q.DurationSecs)
	return SourceResult{lyr: r.lyrics, yrc: r.yrc, tr: r.tr, trLang: r.trLang, roma: r.roma, bg: r.bg, songwriters: r.songwriters}
}

// ProbeOwnTrack:缓存按歌名、歌手、专辑、时长做键,共用的两首探测曲不带时长,问不到。
func (p betterLyricsProvider) ProbeOwnTrack(ctx context.Context) bool {
	t := p.desc.Probe
	return !betterLyricsLyric(ctx, t.Artist, t.Title, t.Album, t.DurationSecs).empty()
}

func betterLyricsLyric(ctx context.Context, artist, title, album string, durationSecs float64) betterLyricsResult {
	// 服务端歌名、歌手缺一个就回 422;缓存键里两样都有,缺了查不到。
	if strings.TrimSpace(title) == "" || strings.TrimSpace(artist) == "" {
		return betterLyricsResult{}
	}
	key := artist + "|" + title + "|" + album + "|" + strconv.Itoa(int(math.Round(durationSecs)))
	if v, ok := betterLyricsCache.get(key); ok {
		return v
	}
	ctx, sub := withLyricSubFetch(ctx)
	r := resolveBetterLyrics(ctx, artist, title, album, durationSecs)
	if !r.empty() && sub.complete(ctx) {
		betterLyricsCache.put(key, r)
	}
	return r
}

// betterLyricsQuery 是问一次用的歌手、歌名、专辑。
type betterLyricsQuery struct{ artist, title, album string }

// betterLyricsQueries 依次要问的写法,去重,最多 3 种。缓存是扩展用户在 YouTube Music 上放歌时按那边的标签存的:
//  1. 本地原样。
//  2. 专辑去掉 Apple 的「 - Single」「 - EP」后缀(那边的单曲没有这个后缀)。
//  3. 清理过的:歌手只留第一位,歌名、专辑去掉括号段和上面那个后缀(「(feat. …)」「(Deluxe Edition)」)。歌名或专辑的括号里写着
//     另一次录音的版本(现场、伴奏……,titleVersionTags)时不问:去掉就成了另一版。时长不知道时也不问:缓存键少了时长,没有别的能
//     核对是不是同一次录音。歌名带着明说第几个的编号(「(Part 2)」,hasStrongTitleIdentifier)时也不问:去掉就成了同系列的另一首。
//
// 纯函数。见 09 章决策 516、525。
func betterLyricsQueries(artist, title, album string, durationSecs float64) []betterLyricsQuery {
	out := []betterLyricsQuery{{artist, title, album}}
	add := func(q betterLyricsQuery) {
		if !slices.Contains(out, q) {
			out = append(out, q)
		}
	}
	bareAlbum := trimSingleOrEPSuffix(album)
	add(betterLyricsQuery{artist, title, bareAlbum})
	if durationSecs > 0 && len(titleVersionTags(title)) == 0 && len(titleVersionTags(album)) == 0 && !hasStrongTitleIdentifier(title) {
		add(betterLyricsQuery{cmp.Or(firstCreditedArtist(artist), artist), cmp.Or(stripParens(title), title), cmp.Or(stripParens(bareAlbum), bareAlbum)})
	}
	return out
}

// resolveBetterLyrics:按 betterLyricsQueries 依次问,命中就解析。没问成记一次 noteLyricSubFetchFailure,不再往下问。
func resolveBetterLyrics(ctx context.Context, artist, title, album string, durationSecs float64) betterLyricsResult {
	for _, q := range betterLyricsQueries(artist, title, album, durationSecs) {
		ttml, err := betterLyricsGetCached(ctx, betterLyricsURL(q.title, q.artist, q.album, durationSecs))
		if err == nil {
			return betterLyricsParse(ttml)
		}
		if !betterLyricsAnsweredNone(err) {
			noteLyricSubFetchFailure(ctx)
			break
		}
	}
	return betterLyricsResult{}
}

// betterLyricsParse 把缓存里的 TTML 解析成结果。没有时间轴的(整份纯文本)不交:缓存里的纯文本版 Apple Music 源本身也有,
// 不值得为它占一个候选。纯函数。
func betterLyricsParse(ttml string) betterLyricsResult {
	p, ok := applemusicParseTTML(betterLyricsAppleDialect(ttml))
	if !ok || p.empty() || !isTimedLRC(p.lrc) {
		return betterLyricsResult{}
	}
	// 空间音频偏移不带:App 要拿 Apple 目录里的立体声曲长比在放的时长才知道用不用,这里没有那个曲长(body 的 dur 是
	// 最后一句的结尾,不是曲长)。
	return betterLyricsResult{lyrics: p.lrc, yrc: p.yrc, tr: p.tr, trLang: p.trLang, roma: p.roma, bg: p.bg, songwriters: p.songwriters}
}

// betterLyricsAppleDialect:`lrc:` 命名空间的那种 TTML 换成 Apple 的写法(`itunes:`、`<iTunesMetadata>`),两种结构相同,
// 只是名字不同;applemusicParseTTML 认 Apple 那一种。纯函数。
func betterLyricsAppleDialect(ttml string) string {
	if !strings.Contains(ttml, betterLyricsLRCNamespace) {
		return ttml
	}
	return betterLyricsDialectReplacer.Replace(ttml)
}

const betterLyricsLRCNamespace = `"http://lrc.red/lyric-ttml-internal"`

var betterLyricsDialectReplacer = strings.NewReplacer(
	`xmlns:lrc=`+betterLyricsLRCNamespace, `xmlns:itunes="http://music.apple.com/lyric-ttml-internal"`,
	`xmlns=`+betterLyricsLRCNamespace, `xmlns="http://music.apple.com/lyric-ttml-internal"`,
	"<sourceMetadata", "<iTunesMetadata", "</sourceMetadata>", "</iTunesMetadata>",
	"lrc:", "itunes:",
)

// betterLyricsURL 拼查询地址:四样都带(缓存键四样都用),时长按整秒,0 不带。纯函数。
func betterLyricsURL(title, artist, album string, durationSecs float64) string {
	v := neturl.Values{}
	v.Set("s", title)
	v.Set("a", artist)
	v.Set("al", album)
	if d := int(math.Round(durationSecs)); d > 0 {
		v.Set("d", strconv.Itoa(d))
	}
	return betterLyricsAPIBase + "/getLyrics?" + v.Encode()
}

// betterLyricsStatusError:除 200 以外的应答状态码。
type betterLyricsStatusError int

func (e betterLyricsStatusError) Error() string { return fmt.Sprintf("status %d", int(e)) }

// betterLyricsAnsweredNone:对方答了「没有」——没缓存(401)、缓存说没有词(404)、参数缺(422)。
func betterLyricsAnsweredNone(err error) bool {
	var se betterLyricsStatusError
	return errors.As(err, &se) &&
		(se == http.StatusUnauthorized || se == http.StatusNotFound || se == http.StatusUnprocessableEntity)
}

// betterLyricsNotCached:这次应答是 Better Lyrics 说缓存里没有这首(401 带 `X-Cache-Status: MISS`),跟别家的 404 一样是正常应答:
// 日志不记 WARN、汇总计 notfound(doHTTPTracked)。不带这个头的 401 照旧算失败:那是对方收紧了不带 key 的访问。
func betterLyricsNotCached(req *http.Request, resp *http.Response) bool {
	return resp.StatusCode == http.StatusUnauthorized && strings.EqualFold(resp.Header.Get("X-Cache-Status"), "MISS") &&
		guardHost(req.URL) == betterLyricsHost
}

// betterLyricsGetCached:betterLyricsAnswerTTL 内同一地址用存下的答复;只存问成了的(取到的、答了没有的)。
func betterLyricsGetCached(ctx context.Context, u string) (string, error) {
	if a, ok := betterLyricsAnswers.get(u); ok {
		return a.ttml, a.err
	}
	ttml, err := betterLyricsGet(ctx, u)
	if err != nil && !betterLyricsAnsweredNone(err) {
		return "", err
	}
	betterLyricsAnswers.put(u, betterLyricsAnswer{ttml: ttml, err: err})
	return ttml, err
}

// betterLyricsGet 发一次 GET。429 给了不超过 lyricSourceShortRetryMax 的 Retry-After、又是前台请求时,等一下重发一次;
// 第一次挂 withLyricSourceRetryPending,一次限流加它的重发只算熔断的一次失败。
func betterLyricsGet(ctx context.Context, u string) (string, error) {
	for attempt := 0; ; attempt++ {
		reqCtx := ctx
		mayRetry := attempt == 0 && outboundLaneOf(ctx) != laneBackground
		if mayRetry {
			reqCtx = withLyricSourceRetryPending(ctx)
		}
		ttml, wait, err := betterLyricsGetOnce(reqCtx, u)
		if wait <= 0 || !mayRetry {
			return ttml, err
		}
		select {
		case <-betterLyricsAfter(wait):
		case <-ctx.Done():
			return "", ctx.Err()
		}
	}
}

// betterLyricsAfter:短重试前等的那一下。测试换成立即放行。
var betterLyricsAfter = time.After

// betterLyricsGetOnce 发一次请求。wait > 0 是对方限流、说了多久之后再来(只在不超过 lyricSourceShortRetryMax 时给)。
func betterLyricsGetOnce(ctx context.Context, u string) (ttml string, wait time.Duration, err error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return "", 0, err
	}
	req.Header.Set("Accept", "application/json")
	req.Header.Set("User-Agent", betterLyricsUserAgent())
	resp, err := doHTTPTracked(lyricHTTPClient(betterLyricsHTTPTimeout), req)
	if err != nil {
		return "", 0, err
	}
	defer resp.Body.Close()
	noteLyricSourceCacheStatus(lyricSourceBetterLyrics, resp.Header.Get("X-Cache-Status"))
	betterLyricsNoteRateLimit(req, resp.StatusCode, resp.Header)
	switch {
	case resp.StatusCode == http.StatusTooManyRequests:
		if d, ok := retryAfterSeconds(resp.Header.Get("Retry-After")); ok && d <= lyricSourceShortRetryMax {
			wait = d
		}
		return "", wait, betterLyricsStatusError(resp.StatusCode)
	case betterLyricsRejectedStatus(resp.StatusCode):
		betterLyricsReportRejected(req.URL)
		return "", 0, betterLyricsStatusError(resp.StatusCode)
	case resp.StatusCode != http.StatusOK:
		if betterLyricsAnsweredNone(betterLyricsStatusError(resp.StatusCode)) {
			betterLyricsReportAccepted(req.URL)
		}
		return "", 0, betterLyricsStatusError(resp.StatusCode)
	}
	raw, err := readLyricSourceBody(req, resp, lyricSourceResponseMaxBytes)
	if err != nil {
		if errors.Is(err, errLyricSourceEmptyAnswer) {
			betterLyricsSetLastFailure(lyricFailureReasonBetterLyricsRejected)
		}
		return "", 0, err
	}
	if betterLyricsLooksLikeWebPage(raw) {
		betterLyricsReportRejected(req.URL)
		return "", 0, errBetterLyricsRejected
	}
	var body struct {
		TTML *string `json:"ttml"`
	}
	if json.NewDecoder(bytes.NewReader(raw)).Decode(&body) != nil || body.TTML == nil {
		betterLyricsSetLastFailure(lyricFailureReasonBetterLyricsEndpointChanged)
		return "", 0, errBetterLyricsEndpointChanged
	}
	betterLyricsReportAccepted(req.URL)
	return *body.TTML, 0, nil
}

// betterLyricsUserAgent:写明 App 名和联系网址。
func betterLyricsUserAgent() string {
	return clientName + "/" + clientVersion + " (+https://github.com/Yudaotor/lyrimuse)"
}

// betterLyricsNoteRateLimit:应答头报这一档的剩余次数到 0 了(`X-RateLimit-Remaining`),而这次还没被拒,先停后台请求一秒:
// 它的令牌桶按秒补,下一次后台请求多半会撞上 429。429 本身由 doHTTPTracked 处理,这里不重复。
func betterLyricsNoteRateLimit(req *http.Request, status int, h http.Header) {
	if status == http.StatusTooManyRequests {
		return
	}
	rem, err := strconv.Atoi(strings.TrimSpace(h.Get("X-RateLimit-Remaining")))
	if err != nil || rem > 0 {
		return
	}
	log.Printf("betterlyrics: rate limit remaining 0 (limit=%s type=%s), pausing background requests",
		h.Get("X-RateLimit-Limit"), h.Get("X-RateLimit-Type"))
	sharedHostGuard().noteLyricSourceThrottled(outboundStateScope(req.Context())+guardHost(req.URL), "1")
}
