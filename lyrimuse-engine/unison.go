package main

import (
	"bytes"
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"net/http"
	neturl "net/url"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

// unisonLyric 是 Unison 这一路:Better Lyrics 的社区歌词库(https://unison.betterlyrics.org ,源码 better-lyrics/unison)。
// 用户提交的词,Apple 格式 TTML、LRC(可带逐字标记)、纯文本三种;带提交者、可信度、对方怎么认出这首歌的。
//
// 只调公开只读的 `GET /lyrics` 和 `GET /lyrics/<编号>`(只在复查时用),不带任何凭证。不提交、不投票、不举报,不碰要签名的接口。
// 应答怎么认:
//   - 200 `{"success":true,"data":{…}}`:有词,过 unisonAccept 才收。
//   - 404 没有(含被隐藏、被删掉的)、400 参数它不收(时长太短这类):算答了没有。
//   - 304:复查时说没变(unisonRecheckVerdict)。
//   - 429 / 503(正在后台认这首歌):没问成;前台给了不超过 lyricSourceShortRetryMax 的 Retry-After 时等一下重发一次。
//   - 401 / 403 / 451、200 却是空应答体或网页:被拒(unison_rejected);200 解不开:接口变了(unison_endpoint_changed)。
//
// 歌词按它的数据许可用:显示的地方要注明出处和提交者(lyricsCreditRecord),存在本机的要带 ETag 复查、对方删了本机也删
// (unisonrecheck.go)。条款、查询写法与各道闸的依据见 09 章决策 539。
type unisonResult struct {
	lyrics, yrc, tr, trLang, roma, bg string
	title, artist, album              string
	songwriters                       []string
	plainOnly                         bool
	// lowConfidence:对方标的可信度是低,见 applyLowConfidenceYield。
	lowConfidence bool
	credit        lyricsCreditRecord
}

func (r unisonResult) empty() bool { return r.lyrics == "" && r.yrc == "" }

const (
	unisonAPIBase = "https://" + unisonSiteHost
	// unisonAnswerTTL:问成了的答复(取到的、答了没有的)存多久,这段时间同一地址不再发。
	unisonAnswerTTL = 30 * time.Minute
	unisonAnswerMax = 512
	// unisonLinkedVideoSlackSecs:按关联视频找到的词,自报的时长跟在放的差到这么多秒以内才收。
	unisonLinkedVideoSlackSecs = 3
)

var (
	// unisonCache:查询 → 取到的词,同一首歌别名轮、重排时不重发。
	unisonCache = newLyricResultCache[unisonResult]()
	// unisonAnswers:查询串 → 对方的答复。没问成的不存。
	unisonAnswers = newTTLCache[unisonAnswer](unisonAnswerTTL, unisonAnswerMax)
)

// unisonAnswer 是一次问成了的答复。found 为假是答了没有。
type unisonAnswer struct {
	found bool
	data  unisonData
	etag  string
	at    int64
}

// unisonData 是应答里要用的字段。
type unisonData struct {
	ID         int64  `json:"id"`
	VideoID    string `json:"videoId"`
	Song       string `json:"song"`
	Artist     string `json:"artist"`
	Album      string `json:"album"`
	Lyrics     string `json:"lyrics"`
	Format     string `json:"format"`
	Confidence string `json:"confidence"`
	MatchedBy  string `json:"matchedBy"`
	Variant    string `json:"variant"`
	Submitter  struct {
		KeyID       string `json:"keyId"`
		DisplayName string `json:"displayName"`
	} `json:"submitter"`
}

// unisonProvider 把 unisonLyric 接到 LyricProvider 上。结果的源名由调度填(runLyricProvider)。
type unisonProvider struct{ desc *ProviderDescriptor }

func (p unisonProvider) Descriptor() *ProviderDescriptor { return p.desc }

func (p unisonProvider) Resolve(ctx context.Context, q ProviderQuery, _ RoundEnv) SourceResult {
	r := unisonLyric(ctx, q.Artist, q.SourceTitle, q.Album, q.DurationSecs)
	return SourceResult{lyr: r.lyrics, yrc: r.yrc, tr: r.tr, trLang: r.trLang, roma: r.roma, bg: r.bg, songwriters: r.songwriters,
		matchTitle: r.title, matchArtist: r.artist, matchAlbum: r.album, plainOnly: r.plainOnly,
		lowConfidence: r.lowConfidence, sourceURL: r.credit.Page, credit: r.credit}
}

// ProbeOwnTrack:没有时长时不按歌名问,共用的两首探测曲不带时长,问不到。
func (p unisonProvider) ProbeOwnTrack(ctx context.Context) bool {
	t := p.desc.Probe
	return !unisonLyric(ctx, t.Artist, t.Title, t.Album, t.DurationSecs).empty()
}

func unisonLyric(ctx context.Context, artist, title, album string, durationSecs float64) unisonResult {
	if strings.TrimSpace(title) == "" || strings.TrimSpace(artist) == "" {
		return unisonResult{}
	}
	q := unisonLookup{artist: artist, title: title, album: album, durationSecs: durationSecs,
		isrc: lyricSourceISRC(ctx, artist, title, album), videoID: youTubeMusicVideoIDFrom(ctx)}
	key := strings.Join([]string{artist, title, album, strconv.Itoa(int(math.Round(durationSecs))), q.isrc, q.videoID}, "|")
	if v, ok := unisonCache.get(key); ok {
		return v
	}
	r := resolveUnison(ctx, q)
	if !r.empty() {
		unisonCache.put(key, r)
	}
	return r
}

// unisonLookup 是一首歌手上有的查询条件。isrc、videoID 是播放器报的,没有就空着。
type unisonLookup struct {
	artist, title, album string
	durationSecs         float64
	isrc, videoID        string
}

// unisonQuery 是问一次:查询串,和只在前一问答了却没收时才问(前一问答了没有,去掉 ISRC 再问同样没有)。
type unisonQuery struct {
	query       string
	afterReject bool
}

// queries 依次要问的,去重,最多 4 次:
//  1. 播放器报了 YouTube 视频编号:按编号问。对方只按编号找,找不到就答没有。
//  2. 歌名、歌手、专辑、时长,有 ISRC 一起带上(对方先按 ISRC 找,找不到再按歌名)。
//  3. 上一问带了 ISRC、答回来的却是别的歌:去掉 ISRC 再问一次。
//  4. 清理过的歌名加第一位歌手。歌名的括号里写着另一次录音的版本(现场、伴奏……)时不问,去掉就成了另一版。
//
// 时长不知道时不按歌名问:对方靠时长分开同名的不同录音。纯函数。
func (l unisonLookup) queries() []unisonQuery {
	var out []unisonQuery
	add := func(v neturl.Values, afterReject bool) {
		q := v.Encode()
		if !slices.ContainsFunc(out, func(o unisonQuery) bool { return o.query == q }) {
			out = append(out, unisonQuery{q, afterReject})
		}
	}
	if unisonVideoIDRe.MatchString(l.videoID) {
		add(neturl.Values{"v": {l.videoID}}, false)
	}
	secs := int(math.Round(l.durationSecs))
	if secs <= 0 {
		if l.isrc != "" {
			add(neturl.Values{"isrc": {l.isrc}}, false)
		}
		return out
	}
	named := func(title, artist, isrc string) neturl.Values {
		v := neturl.Values{"song": {title}, "artist": {artist}, "duration": {strconv.Itoa(secs)}}
		if a := strings.TrimSpace(l.album); a != "" {
			v.Set("album", a)
		}
		if isrc != "" {
			v.Set("isrc", isrc)
		}
		return v
	}
	add(named(l.title, l.artist, l.isrc), false)
	if l.isrc != "" {
		add(named(l.title, l.artist, ""), true)
	}
	if len(titleVersionTags(l.title)) == 0 {
		title := trimSingleOrEPSuffix(cmp.Or(stripParens(l.title), l.title))
		if artist := cmp.Or(artistCreditPrimary(l.artist), l.artist); title != l.title || artist != l.artist {
			add(named(title, artist, ""), false)
		}
	}
	return out
}

// resolveUnison:按 queries 依次问,第一份收得下的就停。没问成记一次 noteLyricSubFetchFailure,不再往下问。
func resolveUnison(ctx context.Context, l unisonLookup) unisonResult {
	rejected := false
	for _, q := range l.queries() {
		if q.afterReject && !rejected {
			continue
		}
		a, err := unisonGetCached(ctx, q.query)
		if err != nil {
			noteLyricSubFetchFailure(ctx)
			break
		}
		if !a.found {
			rejected = false
			continue
		}
		if r := unisonAccept(l, a, q.query); !r.empty() {
			return r
		}
		rejected = true
	}
	return unisonResult{}
}

// unisonAccept 核对一份答复是不是这首歌,是就解析成结果。纯函数。
func unisonAccept(l unisonLookup, a unisonAnswer, query string) unisonResult {
	d := a.data
	if !unisonIdentityFits(l, d) {
		return unisonResult{}
	}
	page := unisonSongPage(d.VideoID)
	// 没有歌词页就注明不了出处,不收。
	if page == "" {
		return unisonResult{}
	}
	r := unisonParse(d.Format, d.Lyrics)
	if r.empty() {
		return unisonResult{}
	}
	r.title, r.artist, r.album = d.Song, d.Artist, d.Album
	r.lowConfidence = strings.EqualFold(d.Confidence, "low")
	r.credit = lyricsCreditRecord{By: lyricsCreditUnison, Page: page, Submitter: d.Submitter.DisplayName,
		SubmitterID: d.Submitter.KeyID, ID: d.ID, Query: query, ETag: a.etag, CheckedAt: a.at}.verified()
	return r
}

// unisonIdentityFits:这份答复是不是在找的这首。
//   - variant 是 explore(对方在试的候选)、own(提交者自己才看得见的)不收。
//   - 版本对不上(现场、英文版……)不收。
//   - 按视频编号、ISRC 找到的:歌名、歌手有一样对得上就收(译名、罗马字写法常常只对上一样)。两样都不沾边的不收,对方登记的
//     ISRC 有挂错歌的。
//   - 按歌名找到的两样都要对。经关联视频找到的还要看 TTML 自报的时长:那个视频可能是另一个版本,时间轴会偏;没有自报时长的不收。
func unisonIdentityFits(l unisonLookup, d unisonData) bool {
	if d.Variant == "explore" || d.Variant == "own" || versionTagsMismatch(l.title, l.album, d.Song, d.Album) {
		return false
	}
	titleFits, artistFits := lyricTitleAccepted(d.Song, l.title), lyricSourceArtistMatches(d.Artist, l.artist)
	switch d.MatchedBy {
	case "", "isrc":
		// 按视频编号问的应答不带 matchedBy。
		return titleFits || artistFits
	case "linked_video":
		body := unisonTTMLBodySecs(d.Lyrics)
		if body <= 0 || math.Abs(body-l.durationSecs) > unisonLinkedVideoSlackSecs {
			return false
		}
	}
	return titleFits && artistFits
}

var unisonTTMLBodyDurRe = regexp.MustCompile(`<body\b[^>]*\bdur="([^"]+)"`)

// unisonTTMLBodySecs:TTML 的 body 自报的时长(秒),没有为 0。
func unisonTTMLBodySecs(ttml string) float64 {
	m := unisonTTMLBodyDurRe.FindStringSubmatch(ttml)
	if m == nil {
		return 0
	}
	return max(0, float64(parseTTMLTime(m[1]))/1000)
}

// unisonParse 把正文解析成结果,认不出、没有词的为空。只看正文自己带不带时间:format 写着 plain 的有带时间轴的。纯函数。
func unisonParse(format, body string) unisonResult {
	body = strings.TrimSpace(strings.TrimPrefix(body, "\ufeff"))
	if format == "ttml" {
		p, ok := applemusicParseTTML(body)
		if !ok || p.empty() || !isTimedLRC(p.lrc) {
			return unisonResult{}
		}
		if unisonBackgroundIsReading(p.lrc, p.bg) {
			p.bg = ""
		}
		return unisonResult{lyrics: p.lrc, yrc: p.yrc, tr: p.tr, trLang: p.trLang, roma: p.roma, bg: p.bg, songwriters: p.songwriters}
	}
	if yrc := enhancedLRCToYRC(body); enhancedLRCMarkerRe.MatchString(body) {
		if lines := yrcToLineLRC(yrc); isTimedLRC(lines) {
			return unisonResult{lyrics: lines, yrc: yrc}
		}
	}
	if isTimedLRC(body) {
		return unisonResult{lyrics: body}
	}
	if body == "" || unisonForeignTimingRe.MatchString(body) || strings.HasPrefix(body, "<") {
		return unisonResult{}
	}
	return unisonResult{lyrics: body, plainOnly: true}
}

// unisonForeignTimingRe:正文里是字幕文件(SRT / WebVTT)的时间行,或零散的 LRC 时间标记。当纯文本收会把时间显示成歌词。
var unisonForeignTimingRe = regexp.MustCompile(`(?m)-->|^\s*\[\d+:\d+`)

// unisonBackgroundIsReading:日文歌的背景人声一栏里放的是谚文读音,不是和声。
func unisonBackgroundIsReading(lyrics, bg string) bool {
	return containsHangul(bg) && !containsKana(bg) && containsKana(lyrics) && !containsHangul(lyrics)
}

// unisonStatusError:除 200 / 304 以外的应答状态码。
type unisonStatusError int

func (e unisonStatusError) Error() string { return fmt.Sprintf("status %d", int(e)) }

// unisonAnsweredNone:对方答了「没有」——没有这首(404)、参数它不收(400、422)。
func unisonAnsweredNone(err error) bool {
	var se unisonStatusError
	return errors.As(err, &se) &&
		(se == http.StatusNotFound || se == http.StatusBadRequest || se == http.StatusUnprocessableEntity)
}

// unisonGetCached:unisonAnswerTTL 内同一查询用存下的答复;只存问成了的。err 非空是没问成。
func unisonGetCached(ctx context.Context, query string) (unisonAnswer, error) {
	if a, ok := unisonAnswers.get(query); ok {
		return a, nil
	}
	a, _, err := unisonGet(ctx, unisonLyricsPath(query), "")
	if err != nil && !unisonAnsweredNone(err) {
		return unisonAnswer{}, err
	}
	unisonAnswers.put(query, a)
	return a, nil
}

// unisonLyricsPath:按查询串问的那个地址(不含主机)。
func unisonLyricsPath(query string) string { return "/lyrics?" + query }

// unisonGet 问一次,path 是 unisonLyricsPath 或 `/lyrics/<编号>`。etag 非空时带 If-None-Match,对方答没变时 unchanged 为真。
// 429 / 503 给了不超过 lyricSourceShortRetryMax 的 Retry-After、又是前台请求时,等一下重发一次;第一次挂 withLyricSourceRetryPending,一次限流加它的重发只算熔断的一次失败。
func unisonGet(ctx context.Context, path, etag string) (a unisonAnswer, unchanged bool, err error) {
	for attempt := 0; ; attempt++ {
		reqCtx := ctx
		mayRetry := attempt == 0 && outboundLaneOf(ctx) != laneBackground
		if mayRetry {
			reqCtx = withLyricSourceRetryPending(ctx)
		}
		a, unchanged, wait, err := unisonGetOnce(reqCtx, path, etag)
		if wait <= 0 || !mayRetry {
			return a, unchanged, err
		}
		select {
		case <-unisonAfter(wait):
		case <-ctx.Done():
			return unisonAnswer{}, false, ctx.Err()
		}
	}
}

// unisonAfter:短重试前等的那一下。测试换成立即放行。
var unisonAfter = time.After

// unisonGetOnce 发一次请求。wait > 0 是对方说了多久之后再来(只在不超过 lyricSourceShortRetryMax 时给)。
func unisonGetOnce(ctx context.Context, path, etag string) (a unisonAnswer, unchanged bool, wait time.Duration, err error) {
	fail := func(err error) (unisonAnswer, bool, time.Duration, error) { return unisonAnswer{}, false, 0, err }
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, unisonAPIBase+path, nil)
	if err != nil {
		return fail(err)
	}
	req.Header.Set("Accept", "application/json")
	req.Header.Set("User-Agent", unisonUserAgent())
	if etag != "" {
		req.Header.Set("If-None-Match", etag)
	}
	resp, err := doHTTPTracked(lyricHTTPClient(unisonHTTPTimeout), req)
	if err != nil {
		return fail(err)
	}
	defer resp.Body.Close()
	status := unisonStatusError(resp.StatusCode)
	switch {
	case resp.StatusCode == http.StatusNotModified && etag != "":
		unisonReportAccepted(req.URL)
		return unisonAnswer{}, true, 0, nil
	case resp.StatusCode == http.StatusTooManyRequests, resp.StatusCode == http.StatusServiceUnavailable:
		if d, ok := retryAfterSeconds(resp.Header.Get("Retry-After")); ok && d <= lyricSourceShortRetryMax {
			wait = d
		}
		return unisonAnswer{}, false, wait, status
	case unisonRejectedStatus(resp.StatusCode):
		unisonReportRejected(req.URL)
		return fail(status)
	case resp.StatusCode != http.StatusOK:
		if unisonAnsweredNone(status) {
			unisonReportAccepted(req.URL)
		}
		return fail(status)
	}
	raw, err := readLyricSourceBody(req, resp, lyricSourceResponseMaxBytes)
	if err != nil {
		if errors.Is(err, errLyricSourceEmptyAnswer) {
			unisonSetLastFailure(lyricFailureReasonUnisonRejected)
		}
		return fail(err)
	}
	if unisonLooksLikeWebPage(raw) {
		unisonReportRejected(req.URL)
		return fail(errUnisonRejected)
	}
	var body struct {
		Data *unisonData `json:"data"`
	}
	if json.NewDecoder(bytes.NewReader(raw)).Decode(&body) != nil || body.Data == nil || body.Data.Lyrics == "" || body.Data.Format == "" {
		unisonSetLastFailure(lyricFailureReasonUnisonEndpointChanged)
		return fail(errUnisonEndpointChanged)
	}
	unisonReportAccepted(req.URL)
	return unisonAnswer{found: true, data: *body.Data, etag: resp.Header.Get("ETag"), at: time.Now().Unix()}, false, 0, nil
}

// unisonUserAgent:写明 App 名、版本和项目网址,对方文档要求的写法。
func unisonUserAgent() string {
	return clientName + "/" + clientVersion + " (https://github.com/Yudaotor/lyrimuse)"
}
