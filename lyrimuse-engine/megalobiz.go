package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"maps"
	"math"
	"net/http"
	neturl "net/url"
	"regexp"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"
)

const (
	// megalobizHourlyBudget:Megalobiz 不带 key 时每个 IP 每天 1000 次,摊到每小时约 41 次。后台(待播队列的预解析)用完这一小时的
	// 就不问它,正在放的那首照问;超了对方回 429,走熔断和后台暂停。登记在描述符的 HourlyBudget。
	megalobizHourlyBudget = 40
	// megalobizDayQuotaReserve:Megalobiz 每天剩到这么多时只留给前台。登记在描述符的 DayQuotaReserve。
	megalobizDayQuotaReserve = 100
)

// megalobizLyric 是 Megalobiz 这一路:公开接口搜索 → 按元数据重新打分排序 → 按名次逐条取词,第一份带时间轴的就用。
// 接口是官方开放的 `api.megalobiz.com/api/public/v1`(开发者说明 https://megalobiz.com/developers),不要账号、不签名,回 JSON。
// 只有逐行(用户手打上传的 LRC,`lines[].time_ms` + `text`),没有逐字、译文、罗马音、封面、专辑。
//
// 条款(见 09 章决策 386):
//   - 不许整库镜像、批量下载,只查用户实际在放的歌:只在正在放的那首、待播队列、手动搜索 / 重新匹配、设置页测试时问,
//     别的轮次(全量扫库、补空扫描、专辑预取、导入清单、开发命令行)一律不问(lyricSourceAllowedForRound,白名单)。
//   - 请求带写明 App 名和联系网址的 User-Agent(megalobizUserAgent)。
//   - 不带 key 时每个 IP 每分钟 30 次、每天 1000 次:令牌桶按每分钟不超过 30 次配(描述符的 HostRates),后台的小时额度见
//     megalobizHourlyBudget,429 走歌词源熔断和后台暂停;应答头报的每日剩余次数见 sourcedayquota.go(剩得少只给前台、
//     用完停到重置)。这几样跟手动搜索的子进程共用一份记账。同一个请求地址的答复存 megalobizAnswerTTL,别名轮不重发。
//   - 显示它的歌词时链回这首在 megalobiz.com 上的歌词页:页地址(`url`)随候选带到条目的 lyrics_source_url,App 在来源处做成链接。
//
// 曲库是用户上传的,写法不齐:约三成条目歌手栏是空的,其中一部分把歌手写进歌名(「Dorofeeva - Кохаю, але не зовсім」),还有挂着下载站
// 标记的(「[SPOTDOWNLOADER.COM] Обійми」)。歌名由 megalobizSongTitle 整理;歌手栏空、也拆不出歌手的条目,只在歌名归一后相同、
// 候选歌名没有本地没有的括号段、时长差不超过 megalobizNoArtistMaxDiffSecs、这一轮没搜到署名是别人的同名同长条目时才收。上传的词里
// 常混着译文、罗马字、别的歌的词:没有别家正文互证的候选在排序层判废(描述符的 RequiresPeerConsensus)。时间轴准度不齐(实测热门歌多数在半秒内,个别整体晚好几秒):
// 正文共识只比文字,整体错开的照样拿共识分,所以另跟正文共识的那几家逐行对一次时间轴,错开的重扣(描述符的 HandTypedTimeline,applyHandTypedTimelinePenalty);
// 没有别家可比时不扣,也不按源写死偏移(09 章决策 294)。
type megalobizResult struct {
	lyrics, title, artist string
	// url:这份歌词在 megalobiz.com 上的歌词页,只收 megalobiz.com 自己的 https 地址(megalobizPageURL)。
	url string
	// durationSecs:这份歌词登记的时长(秒,带小数),0 = 没给。
	durationSecs float64
}

const (
	megalobizAPIBase = "https://api.megalobiz.com/api/public/v1"
	// megalobizSearchLimit:一次搜索取几条。同名的翻唱、Remix、别人传的另一份常排在后面几位,10 条够把原版留在里面。
	megalobizSearchLimit = 10
	// megalobizMaxCandidatesToFetch:过了闸之后最多取几份词。条目全是带时间轴的 LRC,第一份取到就用,
	// 不像 VIBE 那样并发取前几名:那只会多耗每天的请求额度。第二份只在第一份没取到(404、不是有效 LRC)时取。
	megalobizMaxCandidatesToFetch = 2
	// megalobizScoreDurationTolerance 跟别的源的时长闸(match.go 的 0.25)取同一个值。
	megalobizScoreDurationTolerance = 0.25
	// megalobizMaxDurationDiffSecs:两边时长都知道时差多少秒就不是同一版,同 VIBE。
	megalobizMaxDurationDiffSecs = 8.0
	// megalobizNoArtistMaxDiffSecs:歌手栏空、也拆不出歌手的条目,时长差不超过这么多才收。Megalobiz 的时长取自上传者的音频、
	// 带小数,同一版跟播放器报的差不过一秒上下;只凭歌名认人,时长要卡得比有歌手的严。
	megalobizNoArtistMaxDiffSecs = 2.0
)

var (
	megalobizMu    sync.Mutex
	megalobizCache = newLyricResultCache[megalobizResult]()
	// megalobizAnswers:请求地址 → 对方的答复(搜索结果含空的、取到的词、答了「没有」的 400 / 404),megalobizAnswerTTL 内同一地址不再发。
	// 别名轮换了歌手再走一遍检索词时,「只按歌名」那条跟首轮一字不差,靠它不重发;没问成的(429、5xx、网络)不存。
	megalobizAnswers = map[string]megalobizAnswer{}
	megalobizNow     = time.Now
)

type megalobizAnswer struct {
	at  time.Time
	val any
	err error
}

const (
	megalobizAnswerTTL = 30 * time.Minute
	// megalobizAnswerMax:存的地址数上限,满了先丢过期的,还满就整份清掉。
	megalobizAnswerMax = 512
)

// megalobizGetCached:按地址取一份答复,megalobizAnswerTTL 内同一地址直接用存下的。recognized 认解出来的应答是不是认识的形状。
// 只存问成了的(含答了没有的 400 / 404);被拒、变形、429、5xx、网络都不存。
func megalobizGetCached[T any](ctx context.Context, u string, recognized func(*T) bool) (T, error) {
	megalobizMu.Lock()
	if a, ok := megalobizAnswers[u]; ok && megalobizNow().Sub(a.at) < megalobizAnswerTTL {
		megalobizMu.Unlock()
		v, _ := a.val.(T)
		return v, a.err
	}
	megalobizMu.Unlock()
	var out T
	err := megalobizGetJSON(ctx, u, &out, func() bool { return recognized(&out) })
	if err != nil && !megalobizAnsweredNone(err) {
		return out, err
	}
	megalobizMu.Lock()
	defer megalobizMu.Unlock()
	now := megalobizNow()
	if len(megalobizAnswers) >= megalobizAnswerMax {
		for k, a := range megalobizAnswers {
			if now.Sub(a.at) >= megalobizAnswerTTL {
				delete(megalobizAnswers, k)
			}
		}
		if len(megalobizAnswers) >= megalobizAnswerMax {
			megalobizAnswers = map[string]megalobizAnswer{}
		}
	}
	megalobizAnswers[u] = megalobizAnswer{at: now, val: out, err: err}
	return out, err
}

// megalobizProvider 把 megalobizLyric 接到 LyricProvider 上。结果的源名由调度填(runLyricProvider);只在用户在听、在找的
// 轮次里问它由描述符的 Rounds 定,调度按它判,这里不看轮次。
type megalobizProvider struct{ desc *ProviderDescriptor }

func (p megalobizProvider) Descriptor() *ProviderDescriptor { return p.desc }

func (p megalobizProvider) Resolve(ctx context.Context, q ProviderQuery, _ RoundEnv) SourceResult {
	r := megalobizLyric(megalobizOutboundContext(ctx), q.Artist, q.SourceTitle, q.Album, q.DurationSecs)
	return SourceResult{lyr: r.lyrics, matchTitle: r.title, matchArtist: r.artist, srcDur: r.durationSecs, sourceURL: r.url}
}

// megalobizOutboundContext:给不是正在放的那首做的手动重新匹配(withManualLyricSearch 加 withOtherTrackRound,lyricsrematch.go)按后台档发,
// 吃小时额度和每日留量:条款只许查用户在听的歌,一批不在放的歌的重新匹配不能把正在放的那首的额度用光。正在放的那首的重新匹配、
// 手动搜索、设置页「测试」照旧算前台。只改 Megalobiz 自己的请求,别的源不动。见 09 章决策 487。
func megalobizOutboundContext(ctx context.Context) context.Context {
	if manualLyricSearch(ctx) && isOtherTrackRound(ctx) && !isBackgroundOutbound(ctx) {
		return withBackgroundOutbound(ctx)
	}
	return ctx
}

func megalobizLyric(ctx context.Context, artist, title, album string, durationSecs float64) megalobizResult {
	// 歌手为空(空白也算)不问:只剩按歌名搜,能过闸的只剩没署名的上传。
	if title == "" || strings.TrimSpace(artist) == "" {
		return megalobizResult{}
	}
	// 带上时长:选候选要过时长闸,同名的不同剪辑不能共用一份结果。
	key := artist + "|" + title + "|" + album + "|" + strconv.Itoa(int(math.Round(durationSecs)))
	megalobizMu.Lock()
	if v, ok := megalobizCache.get(key); ok {
		megalobizMu.Unlock()
		return v
	}
	megalobizMu.Unlock()

	ctx, sub := withLyricSubFetch(ctx)
	r := resolveMegalobizLyric(ctx, artist, title, album, durationSecs)
	if r.lyrics != "" && sub.complete(ctx) {
		megalobizMu.Lock()
		megalobizCache.put(key, r)
		megalobizMu.Unlock()
	}
	return r
}

// megalobizSearchItem 是搜索结果里用得上的字段。
type megalobizSearchItem struct {
	ID       int64   `json:"id"`
	Title    string  `json:"title"`
	Artist   string  `json:"artist"`
	Duration float64 `json:"duration"`
	URL      string  `json:"url"`
}

type megalobizLine struct {
	TimeMs int    `json:"time_ms"`
	Text   string `json:"text"`
}

// megalobizLRCBody 是 /lrc/{id} 的应答。
type megalobizLRCBody struct {
	ID       int64           `json:"id"`
	Title    string          `json:"title"`
	Artist   string          `json:"artist"`
	Duration float64         `json:"duration"`
	URL      string          `json:"url"`
	Lines    []megalobizLine `json:"lines"`
	LRC      string          `json:"lrc"`
}

// megalobizLRCShape:取词应答加一位「认不认识」:有 lines 或 lrc 这两个字段之一才认识。
type megalobizLRCShape struct {
	megalobizLRCBody
	known bool
}

func (s *megalobizLRCShape) UnmarshalJSON(b []byte) error {
	if err := json.Unmarshal(b, &s.megalobizLRCBody); err != nil {
		return err
	}
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(b, &fields); err != nil {
		return err
	}
	_, lines := fields["lines"]
	_, lrc := fields["lrc"]
	s.known = lines || lrc
	return nil
}

// megalobizStatusError:Megalobiz 回了非 200。404(没有这份词)、400(参数不合它的意)是答了「没有」,不算没问成;
// 429(超了每分钟 / 每天的次数)、5xx 和被拒(401 / 403 / 451,megalobizfailure.go)是没问成。
type megalobizStatusError int

func (e megalobizStatusError) Error() string { return fmt.Sprintf("status %d", int(e)) }

func megalobizAnsweredNone(err error) bool {
	var se megalobizStatusError
	return errors.As(err, &se) && (se == http.StatusNotFound || se == http.StatusBadRequest)
}

// megalobizUserAgent:条款要求带上写明 App 名和联系网址的 User-Agent,联系网址用仓库主页。
func megalobizUserAgent() string {
	return clientName + "/" + clientVersion + " (+https://github.com/Yudaotor/lyrimuse)"
}

// megalobizGetJSON 发一次 GET,200 应答解进 out,再由 recognized 认形状。被拒、变形的认法见 megalobizfailure.go 文件头。
func megalobizGetJSON(ctx context.Context, u string, out any, recognized func() bool) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return err
	}
	req.Header.Set("Accept", "application/json")
	req.Header.Set("User-Agent", megalobizUserAgent())
	resp, err := doHTTPTracked(lyricHTTPClient(megalobizHTTPTimeout), req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	noteSourceDayQuota(lyricSourceMegalobiz, resp.StatusCode, resp.Header, time.Now())
	if resp.StatusCode != http.StatusOK {
		if megalobizRejectedStatus(resp.StatusCode) {
			megalobizReportRejected(req.URL)
		}
		return megalobizStatusError(resp.StatusCode)
	}
	raw, err := readLyricSourceBody(req, resp, lyricSourceResponseMaxBytes)
	if err != nil {
		// 空应答体是网关整体拒收(readLyricSourceBody 已记进接口熔断);读到一半断了线是没问成。
		if errors.Is(err, errLyricSourceEmptyAnswer) {
			megalobizSetLastFailure(lyricFailureReasonMegalobizRejected)
		}
		return err
	}
	if megalobizLooksLikeWebPage(raw) {
		megalobizReportRejected(req.URL)
		return errMegalobizRejected
	}
	if json.NewDecoder(bytes.NewReader(raw)).Decode(out) != nil || !recognized() {
		megalobizSetLastFailure(lyricFailureReasonMegalobizEndpointChanged)
		return errMegalobizEndpointChanged
	}
	megalobizReportAccepted(req.URL)
	return nil
}

// megalobizSearchURL 拼搜索地址。artist 为空时不带这个参数(只按歌名搜);时长按整秒给,0 不给。纯函数,便于单测。
func megalobizSearchURL(title, artist string, durationSecs float64) string {
	q := neturl.Values{}
	q.Set("title", title)
	if artist != "" {
		q.Set("artist", artist)
	}
	if d := int(math.Round(durationSecs)); d > 0 {
		q.Set("duration", strconv.Itoa(d))
	}
	q.Set("limit", strconv.Itoa(megalobizSearchLimit))
	return megalobizAPIBase + "/search?" + q.Encode()
}

// megalobizSearchBody 是 /search 的应答。真实查无是 {"query":…,"count":0,"results":[]},没有 results 就是换了形状。
type megalobizSearchBody struct {
	Results *[]megalobizSearchItem `json:"results"`
}

func megalobizSearch(ctx context.Context, title, artist string, durationSecs float64) ([]megalobizSearchItem, error) {
	out, err := megalobizGetCached(ctx, megalobizSearchURL(title, artist, durationSecs), func(b *megalobizSearchBody) bool { return b.Results != nil })
	if err != nil {
		return nil, err
	}
	return *out.Results, nil
}

func megalobizFetchLRC(ctx context.Context, id int64) (megalobizLRCBody, error) {
	out, err := megalobizGetCached(ctx, fmt.Sprintf("%s/lrc/%d", megalobizAPIBase, id), func(b *megalobizLRCShape) bool { return b.known })
	return out.megalobizLRCBody, err
}

// megalobizIDTagRe:LRC 开头的标签行([ar:]、[ti:]、[length:]、[re:Megalobiz]、[by:]、[offset:]…)。
var megalobizIDTagRe = regexp.MustCompile(`^\[[A-Za-z]+:[^\]]*\]$`)

// megalobizStampFragRe:句子开头粘着的时间戳碎片,里面可以夹空格(「[00: 18.73]」「[ 01:28.33]」「[00:34.63 ]」)。
var megalobizStampFragRe = regexp.MustCompile(`^\[\s*(\d{1,2})\s*:\s*(\d{1,2})\s*(?:[.:]\s*(\d{1,3}))?\s*\]\s*`)

// megalobizURLLineRe:整句只是一个网址或域名(「https://lyricstranslate.com/…」「www.megalobiz.com」)。
var megalobizURLLineRe = regexp.MustCompile(`(?i)^(?:https?://\S+|www\.\S+|[a-z0-9-]+(?:\.[a-z0-9-]+)*\.(?:com|net|org|io|co|me|info|ru|tv|fm|to)(?:/\S*)?)$`)

// megalobizMaxDroppedLines:拼 LRC 时因时间倒退丢的句子超过这么多,整份不用、换下一份。见 09 章决策 487。
const megalobizMaxDroppedLines = 1

// megalobizStripStampFragments:去掉句子开头的时间戳碎片,返回剩下的正文和第一个碎片的毫秒数(没有碎片时 ok 为 false)。
func megalobizStripStampFragments(text string) (rest string, ms int, ok bool) {
	rest = text
	for {
		m := megalobizStampFragRe.FindStringSubmatch(rest)
		if m == nil {
			return strings.TrimSpace(rest), ms, ok
		}
		if !ok {
			ms, ok = lrcStampMs(m), true
		}
		rest = strings.TrimLeft(rest[len(m[0]):], "] ")
	}
}

// megalobizLineText:一句正文整理后的样子。上传者加的装饰行(「====」「~」这类没有字母数字的)写成空句;keep 为 false 的
// 是整句只有网址、要去掉的。
func megalobizLineText(text string) (out string, keep bool) {
	text = strings.TrimSpace(text)
	if megalobizURLLineRe.MatchString(text) {
		return "", false
	}
	if megalobizAlnumCount(text) == 0 {
		return "", true
	}
	return text, true
}

// megalobizBuildLRC 把 lines 拼成 LRC,另返回因时间倒退丢掉的句数。空句写成只有时间戳的行(一句唱完、后面是间奏的标记);
// 装饰行同空句处理;整句只是网址的去掉;句子开头粘着的时间戳碎片去掉,这句的 time_ms 是 0 时用碎片里的时间;时间倒退的句子丢掉、
// 计数。lines 是空的时退回应答里的 lrc 全文(megalobizBuildLRCText)。纯函数,便于单测。
func megalobizBuildLRC(body megalobizLRCBody) (lrc string, dropped int) {
	if len(body.Lines) == 0 {
		return megalobizBuildLRCText(body.LRC), 0
	}
	var b strings.Builder
	last := -1
	for _, l := range body.Lines {
		ms := l.TimeMs
		text, fragMs, ok := megalobizStripStampFragments(strings.TrimSpace(l.Text))
		if ok && ms == 0 {
			ms = fragMs
		}
		text, keep := megalobizLineText(text)
		if !keep {
			continue
		}
		if ms < 0 || ms < last {
			dropped++
			continue
		}
		last = ms
		b.WriteString(formatLRCStamp(ms) + text + "\n")
	}
	return b.String(), dropped
}

// megalobizBuildLRCText:lrc 全文拼成 LRC。标签行去掉,[offset:] 留在最前面(App 显示时应用);一句带几个时间戳的拆成几句;
// 不带时间戳的行去掉;按时间排序。正文的整理同 megalobizLineText。纯函数,便于单测。
func megalobizBuildLRCText(raw string) string {
	type timed struct {
		ms   int
		text string
	}
	var offset string
	var lines []timed
	for _, l := range strings.Split(strings.ReplaceAll(raw, "\r\n", "\n"), "\n") {
		l = strings.TrimSpace(l)
		if megalobizIDTagRe.MatchString(l) {
			if offset == "" && lrcOffsetTagRe.MatchString(l) {
				offset = l
			}
			continue
		}
		var stamps []int
		for {
			m := lrcTimestampCaptureRe.FindStringSubmatchIndex(l)
			if m == nil || m[0] != 0 {
				break
			}
			stamps = append(stamps, lrcStampMs(lrcTimestampCaptureRe.FindStringSubmatch(l[:m[1]])))
			l = l[m[1]:]
		}
		text, keep := megalobizLineText(l)
		if !keep {
			continue
		}
		for _, ms := range stamps {
			lines = append(lines, timed{ms, text})
		}
	}
	sort.SliceStable(lines, func(i, j int) bool { return lines[i].ms < lines[j].ms })
	var b strings.Builder
	if offset != "" {
		b.WriteString(offset + "\n")
	}
	for _, l := range lines {
		b.WriteString(formatLRCStamp(l.ms) + l.text + "\n")
	}
	return b.String()
}

// megalobizMarkupRe:有人把别的编辑器的分段标记(「{00:02.65,A]」)原样粘进了正文。
var megalobizMarkupRe = regexp.MustCompile(`\{\d+:\d+(?:\.\d+)?,`)

// megalobizMarkupHeavy:带这种标记的句子超过五分之一,整份当坏的不用,换下一份。纯函数,便于单测。
func megalobizMarkupHeavy(lrc string) bool {
	total, marked := 0, 0
	for _, l := range strings.Split(lrc, "\n") {
		if strings.TrimSpace(l) == "" {
			continue
		}
		total++
		if megalobizMarkupRe.MatchString(l) {
			marked++
		}
	}
	return total > 0 && marked*5 > total
}

// megalobizPageURL:只收 megalobiz.com 自己的 https 歌词页(默认端口),别的地址(含 http、别的域名、别的端口)一律当没给。
// App 侧 LyricsSourceLink.url 同一口径,两边一起改。纯函数,便于单测。
func megalobizPageURL(raw string) string {
	u, err := neturl.Parse(strings.TrimSpace(raw))
	if err != nil || u.Scheme != "https" || u.User != nil || (u.Port() != "" && u.Port() != "443") {
		return ""
	}
	if h := strings.ToLower(u.Hostname()); h != "megalobiz.com" && h != "www.megalobiz.com" {
		return ""
	}
	return u.String()
}

// megalobizSiteTagRe:歌名开头挂的下载站标记(「[SPOTDOWNLOADER.COM] 」),方括号里带点号的才算。
var megalobizSiteTagRe = regexp.MustCompile(`^\s*\[[^\]]*\.[^\]]*\]\s*`)

// megalobizSitePrefixRe:歌名开头不带方括号的下载站前缀(「y2mate.com - 」)。
var megalobizSitePrefixRe = regexp.MustCompile(`(?i)^\s*(?:www\.)?[a-z0-9][a-z0-9-]*(?:\.[a-z0-9-]+)*\.(?:com|net|org|io|me|to|cc|co|ru|info|biz|xyz|app|site|online)\s+-\s+`)

// megalobizTrackNoRe:歌名开头的曲序(「01 - 」「01. 」)。
var megalobizTrackNoRe = regexp.MustCompile(`^\s*\d{1,3}\s*[-.]\s+`)

// megalobizSongTitle 整理一条搜索结果的歌名和歌手。去掉开头的下载站标记(带不带方括号都算);原样对不上本地歌名时依次试:去掉开头的
// 曲序;按第一个「 - 」拆成两半。歌手栏空时,「歌手 - 歌名」拆出来的歌名对得上本地歌名就拆,「歌名 - 歌手」还要拆出来的歌手对得上
// 本地歌手才拆;歌手栏有字时,哪一半对得上本地歌名、另一半对得上歌手栏或本地歌手才拆,歌手照用歌手栏。纯函数,便于单测。
func megalobizSongTitle(rawTitle, rawArtist, localTitle, localArtist string) (title, artist string) {
	title = strings.TrimSpace(megalobizSiteTagRe.ReplaceAllString(rawTitle, ""))
	title = strings.TrimSpace(megalobizSitePrefixRe.ReplaceAllString(title, ""))
	artist = strings.TrimSpace(rawArtist)
	if lyricTitleAccepted(title, localTitle) {
		return title, artist
	}
	if t := strings.TrimSpace(megalobizTrackNoRe.ReplaceAllString(title, "")); t != title && lyricTitleAccepted(t, localTitle) {
		return t, artist
	}
	left, right, ok := strings.Cut(title, " - ")
	if !ok {
		return title, artist
	}
	left, right = strings.TrimSpace(left), strings.TrimSpace(right)
	if left == "" || right == "" {
		return title, artist
	}
	if artist == "" {
		switch {
		case lyricTitleAccepted(right, localTitle):
			return right, left
		case lyricTitleAccepted(left, localTitle) && lyricSourceArtistMatches(right, localArtist):
			return left, right
		}
		return title, artist
	}
	for _, half := range [][2]string{{right, left}, {left, right}} {
		if lyricTitleAccepted(half[0], localTitle) && (lyricSourceArtistMatches(half[1], artist) || lyricSourceArtistMatches(half[1], localArtist)) {
			return half[0], artist
		}
	}
	return title, artist
}

// megalobizUploadWords:上传者写在标题里、共用版本闸(versionTagsMismatch)不认的版本写法,键是规范名。只看括号段和最后一个「 - 」
// 之后;拉丁、西里尔字母的按整词比,汉字、假名、谚文的按子串比。只在 Megalobiz 的挑选里用(megalobizUploadTagsMismatch),加进共用
// 词表会改掉别的源的版本判定,见 09 章决策 487。
var megalobizUploadWords = map[string][]string{
	"romanized":   {"easy lyrics", "romanized", "romanization", "romanisation", "romaji", "pinyin"},
	"translation": {"translation", "translated", "traducción", "traduccion", "traducida", "traducido", "tradução", "traducao", "traduzione", "traduction", "übersetzung", "перевод", "переклад", "翻译", "翻譯", "번역", "和訳", "日本語訳"},
	"subtitled":   {"sub español", "sub espanol", "sub esp", "subtitulado", "subtitulada", "legendado", "legendada"},
	"spanish":     {"spanish version", "versión en español", "version en español", "version en espanol", "versión español", "en español"},
	"cover":       {"cover", "covered", "covers"},
	"sped up":     {"sped up", "speed up", "speedup"},
	"nightcore":   {"nightcore", "daycore"},
	"slowed":      {"slowed", "reverb"},
	"8d":          {"8d"},
	"tv size":     {"tv size"},
}

// megalobizVideoWords:视频版、从视频网站扒下来的文件名。不直接拒,时长卡得跟只凭歌名认人一样严(megalobizVideoUpload)。
var megalobizVideoWords = []string{"official video", "official music video", "music video", "video oficial", "vídeo oficial", "videoclip",
	"video clip", "clip officiel", "lyric video", "lyrics video", "mv", "m v", "mp3"}

// megalobizBitrateRe:文件名里的码率(「MP3_160K」的 160k、「320kbps」)。
var megalobizBitrateRe = regexp.MustCompile(`^\d{2,3}k(?:bps)?$`)

// megalobizTagSegments:fields 里要看版本词的那几段:括号段和最后一个「 - 」之后。
func megalobizTagSegments(fields ...string) []string {
	var out []string
	for _, f := range fields {
		segs := parentheticalSegments(f)
		if i := strings.LastIndex(f, " - "); i >= 0 {
			segs = append(segs, f[i+len(" - "):])
		}
		out = append(out, segs...)
	}
	return out
}

// megalobizSegmentHas:seg 里有没有 form 这个写法。
func megalobizSegmentHas(seg, form string) bool {
	if containsCJKScript(form) {
		return strings.Contains(seg, form)
	}
	return strings.Contains(" "+strings.Join(genieVersionTokens(seg), " ")+" ", " "+form+" ")
}

// megalobizUploadTags 收这几个字段里的上传版本词(megalobizUploadWords 的键)。
func megalobizUploadTags(fields ...string) map[string]bool {
	out := map[string]bool{}
	for _, seg := range megalobizTagSegments(fields...) {
		for key, forms := range megalobizUploadWords {
			for _, w := range forms {
				if megalobizSegmentHas(seg, w) {
					out[key] = true
				}
			}
		}
	}
	return out
}

// megalobizUploadTagsMismatch:本地(歌名 + 专辑)和候选歌名带的上传版本词不一样。两边对称比:本地也带同一个词的不算。
func megalobizUploadTagsMismatch(localTitle, localAlbum, candTitle string) bool {
	return !maps.Equal(megalobizUploadTags(localTitle, localAlbum), megalobizUploadTags(candTitle))
}

// megalobizVideoTagged:这几个字段里带视频版或码率文件名的写法。
func megalobizVideoTagged(fields ...string) bool {
	for _, seg := range megalobizTagSegments(fields...) {
		for _, w := range megalobizVideoWords {
			if megalobizSegmentHas(seg, w) {
				return true
			}
		}
		if slices.ContainsFunc(genieVersionTokens(seg), megalobizBitrateRe.MatchString) {
			return true
		}
	}
	return false
}

// megalobizVideoUpload:候选歌名带视频版写法、本地没有。
func megalobizVideoUpload(candTitle, localTitle, localAlbum string) bool {
	return megalobizVideoTagged(candTitle) && !megalobizVideoTagged(localTitle, localAlbum)
}

// megalobizPick 是过了闸的一条搜索结果。
type megalobizPick struct {
	item         megalobizSearchItem
	name, credit string
	score        int
	// diff:两边时长差(秒);任一边不知道时是 +Inf。同分时差得少的排前面,差距不到 megalobizSameDiffSecs 的先比 cover。
	diff float64
	// cover:署名盖住本地几位歌手。
	cover int
}

// megalobizSameDiffSecs:同分的两条时长差相差不到这么多时算一样长(上传者的音频跟播放器差零点几秒是常事),先比署名盖住几位歌手。
const megalobizSameDiffSecs = 0.5

// megalobizCandidate 给一条搜索结果打分,越高越像本地这首;ok 为 false = 淘汰。Megalobiz 没有专辑,歌手对不上时没有三角验证可走。
// 时长闸是 sourceDurationFits(12%)加 8 秒两道;候选没给时长时不判、也没有时长分,排在有时长的后面,取词时再按应答里的时长判一次。
// 纯函数,便于单测。
func megalobizCandidate(item megalobizSearchItem, artist, title, album string, durationSecs float64) (megalobizPick, bool) {
	name, credit := megalobizSongTitle(item.Title, item.Artist, title, artist)
	p := megalobizPick{item: item, name: name, credit: credit, diff: math.Inf(1)}
	if !lyricTitleAccepted(name, title) || versionTagsMismatch(title, album, name, "") || megalobizUploadTagsMismatch(title, album, name) {
		return p, false
	}
	known := durationSecs > 0 && item.Duration > 0
	if known {
		p.diff = math.Abs(item.Duration - durationSecs)
	}
	p.score = 100
	switch {
	case credit != "":
		if !lyricSourceArtistMatches(credit, artist) {
			return p, false
		}
		p.score += 30
		p.cover = megalobizCreditCover(credit, artist)
	default:
		// 只凭歌名认人:歌名去掉括号后归一要完全相同,候选歌名带着本地没有的括号段(「(From The Lion King Soundtrack)」)不收,
		// 时长两边都要知道、而且卡得更严。
		if normLoose(stripParens(name)) != normLoose(stripParens(title)) ||
			(stripParens(name) != name && normLoose(name) != normLoose(title)) ||
			!known || p.diff > megalobizNoArtistMaxDiffSecs {
			return p, false
		}
	}
	if megalobizVideoUpload(name, title, album) && (!known || p.diff > megalobizNoArtistMaxDiffSecs) {
		return p, false
	}
	if known {
		if !sourceDurationFits(durationSecs, item.Duration) || p.diff > megalobizMaxDurationDiffSecs {
			return p, false
		}
		p.score += int((1 - p.diff/durationSecs) * 50)
	}
	return p, true
}

// megalobizCandidateScore:megalobizCandidate 的分数,淘汰的是 -1。纯函数,便于单测。
func megalobizCandidateScore(item megalobizSearchItem, artist, title, album string, durationSecs float64) int {
	if p, ok := megalobizCandidate(item, artist, title, album, durationSecs); ok {
		return p.score
	}
	return -1
}

// megalobizCreditCover:署名 credit 盖住本地 artist 里的几位歌手。
func megalobizCreditCover(credit, artist string) int {
	got := artistCreditParts(credit)
	n := 0
	for _, want := range artistCreditParts(artist) {
		if slices.ContainsFunc(got, func(g string) bool { return artistMatches(g, want) }) {
			n++
		}
	}
	return n
}

// megalobizTitleCreditedToOthers:items 里有署名对不上本地歌手、歌名去括号后归一跟本地相同、时长差不超过
// megalobizNoArtistMaxDiffSecs 的条目:曲库说这个歌名加这个时长是别人的歌,歌手栏空的那些就不收(同名的别的歌、别人的译文)。
func megalobizTitleCreditedToOthers(items []megalobizSearchItem, artist, title string, durationSecs float64) bool {
	for _, it := range items {
		name, credit := megalobizSongTitle(it.Title, it.Artist, title, artist)
		if credit == "" || lyricSourceArtistMatches(credit, artist) || normLoose(stripParens(name)) != normLoose(stripParens(title)) {
			continue
		}
		if durationSecs > 0 && it.Duration > 0 && math.Abs(it.Duration-durationSecs) <= megalobizNoArtistMaxDiffSecs {
			return true
		}
	}
	return false
}

// megalobizQuery 是一次搜索的两个参数。
type megalobizQuery struct{ title, artist string }

// megalobizQueries:按顺序要搜的检索词(「清理过的歌名 + 第一位歌手」、只按歌名、原样的歌名),去掉空的和重复的。
// 不带歌手、歌名里字母数字不到 megalobizMinQueryAlnum 个的不搜:接口回 400 还扣额度。纯函数,便于单测。
func megalobizQueries(artist, title string) []megalobizQuery {
	qTitle := strings.TrimSpace(lyricQueryTitle(title))
	raw := strings.TrimSpace(title)
	var out []megalobizQuery
	for _, q := range []megalobizQuery{{qTitle, strings.TrimSpace(firstCreditedArtist(artist))}, {qTitle, ""}, {raw, ""}} {
		if q.title == "" || slices.Contains(out, q) {
			continue
		}
		if q.artist == "" && megalobizAlnumCount(q.title) < megalobizMinQueryAlnum {
			continue
		}
		out = append(out, q)
	}
	return out
}

// megalobizMinQueryAlnum:接口要求检索词里至少有这么多个字母或数字(「at least 2 letters or digits」)。
const megalobizMinQueryAlnum = 2

func megalobizAlnumCount(s string) int {
	n := 0
	for _, r := range s {
		if unicode.IsLetter(r) || unicode.IsDigit(r) {
			n++
		}
	}
	return n
}

// resolveMegalobizLyric:先按「歌名 + 第一位歌手」搜,一条都没过闸再只按歌名搜(歌手在 Megalobiz 上常是另一种写法或干脆空着),
// 还没有且歌名被清理过时再按原样的歌名搜一次;搜索没问成(被拒、变形、429、5xx、网络)记没问成、整轮收手。搜到过署名是别人的
// 同名同长条目时,歌手栏空的不收(megalobizTitleCreditedToOthers)。过闸的按分数排,同分按时长差、署名盖住的本地歌手数排,逐条取词,
// 第一份能用的就交。不能用的:不是有效 LRC、编辑器标记过多、时间倒退丢句超过 megalobizMaxDroppedLines、本地歌名 / 歌手 / 专辑带汉字或
// 假名而这份一个中日韩字都没有(拼音、罗马字,lyricsLookRomanized)、候选没给时长而应答里的时长过不了时长闸。
func resolveMegalobizLyric(ctx context.Context, artist, title, album string, durationSecs float64) megalobizResult {
	queries := megalobizQueries(artist, title)
	var candidates []megalobizPick
	shadowed := false
	for qi, q := range queries {
		items, err := megalobizSearch(ctx, q.title, q.artist, durationSecs)
		if err != nil {
			if megalobizAnsweredNone(err) {
				if qi < len(queries)-1 {
					continue
				}
				return megalobizResult{}
			}
			noteLyricSubFetchFailure(ctx)
			return megalobizResult{}
		}
		shadowed = shadowed || megalobizTitleCreditedToOthers(items, artist, title, durationSecs)
		for _, it := range items {
			if it.ID <= 0 || slices.ContainsFunc(candidates, func(c megalobizPick) bool { return c.item.ID == it.ID }) {
				continue
			}
			if p, ok := megalobizCandidate(it, artist, title, album, durationSecs); ok && !(shadowed && p.credit == "") {
				candidates = append(candidates, p)
			}
		}
		if len(candidates) > 0 {
			break
		}
	}
	if len(candidates) == 0 {
		return megalobizResult{}
	}
	sort.SliceStable(candidates, func(i, j int) bool {
		a, b := candidates[i], candidates[j]
		if a.score != b.score {
			return a.score > b.score
		}
		if math.Abs(a.diff-b.diff) > megalobizSameDiffSecs && a.diff != b.diff {
			return a.diff < b.diff
		}
		if a.cover != b.cover {
			return a.cover > b.cover
		}
		return a.diff < b.diff
	})
	if len(candidates) > megalobizMaxCandidatesToFetch {
		candidates = candidates[:megalobizMaxCandidatesToFetch]
	}
	hanKanaLocal := false
	for _, f := range []string{title, artist, album} {
		hanKanaLocal = hanKanaLocal || containsHan(f) || containsKana(f)
	}
	for _, c := range candidates {
		body, err := megalobizFetchLRC(ctx, c.item.ID)
		if err != nil {
			if !megalobizAnsweredNone(err) {
				noteLyricSubFetchFailure(ctx)
				return megalobizResult{}
			}
			continue
		}
		lrc, dropped := megalobizBuildLRC(body)
		if !isTimedLRC(lrc) || megalobizMarkupHeavy(lrc) {
			continue
		}
		if dropped > megalobizMaxDroppedLines {
			log.Printf("megalobiz: %d drops %d lines whose time goes backwards, skipping it", c.item.ID, dropped)
			continue
		}
		if hanKanaLocal && lyricsLookRomanized(lrc) {
			log.Printf("megalobiz: %d has no CJK characters for a Chinese or Japanese song, skipping it (romanized lyrics)", c.item.ID)
			continue
		}
		d := c.item.Duration
		if body.Duration > 0 {
			d = body.Duration
		}
		if c.item.Duration <= 0 && durationSecs > 0 && d > 0 &&
			(!sourceDurationFits(durationSecs, d) || math.Abs(d-durationSecs) > megalobizMaxDurationDiffSecs) {
			continue
		}
		page := megalobizPageURL(body.URL)
		if page == "" {
			page = megalobizPageURL(c.item.URL)
		}
		return megalobizResult{lyrics: lrc, title: c.name, artist: c.credit, url: page, durationSecs: d}
	}
	return megalobizResult{}
}
