package main

import (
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
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"
)

// genieLyric 是 Genie(지니뮤직)这一路:搜索 → 按元数据重新打分排序 → 按名次逐条取词,第一份能用的同步歌词就停。
// 搜索是 App 端的 `app.genie.co.kr/search/category/songs.json`,一条结果里带齐歌名、歌手、专辑、时长、封面和纯文本歌词;
// 同步歌词是 `dn.genie.co.kr/app/purchase/get_msl.asp`,回 JSONP「起点毫秒 → 一句」的对照表。都不要账号、不签名。
//
// 只有逐行,没有逐字和译文。没有同步歌词时取词回 200「NOT FOUND LYRICS」,这时用搜索结果自带的纯文本交 plainOnly;取词没问成时
// 同样退到这一条的纯文本。19 禁曲目照样取得到词,不跳过。写法跟 VIBE 一样按韩国习惯(歌名的韩文读音括号、「本名 (别名)」歌手),
// 歌名清理和检索词清理沿用 vibeSongTitle / vibeQueryText。同步歌词开头有时多出歌名、歌手各一行(geniePrefixHeaderLines 去掉);
// 中文、日文歌的同步歌词常是拼音、罗马音(原文常只在纯文本里,纯文本有时也是拼音),不交。被拒与接口变形见 geniefailure.go。
//
// App 端接口、没有公开文档,跟 vibe.go / kuwo.go 同一类风险。
type genieResult struct {
	lyrics, title, artist, album, cover string
	// durationSecs:搜索结果自报的时长(`duration.time`,秒),0 = 没给。
	durationSecs float64
	plainOnly    bool
	// askedSecs:进缓存时这一问带的本地时长,命中条件见 sameAskedDuration。不是结果的一部分。
	askedSecs float64
}

const (
	genieSearchURL = "https://app.genie.co.kr/search/category/songs.json"
	genieLyricURL  = "https://dn.genie.co.kr/app/purchase/get_msl.asp"
	genieImageBase = "https://image.genie.co.kr"
	// genieSearchSize:请求里带的每页条数。接口不认它,热门歌一次照样回 25 条左右,全都看。
	genieSearchSize = 10
	// genieMaxCandidatesToFetch:过了身份闸之后按名次逐条取词,最多取几条。
	genieMaxCandidatesToFetch = 3
	// genieMaxDurationDiffSecs:两边时长都知道时差多少秒就不是同一版,口径同 VIBE(09 章决策 283)。比例那道是 sourceDurationFits,
	// 两道都要过。
	genieMaxDurationDiffSecs = 8.0
	// genieNoLyrics:取词接口对没有同步歌词的曲目回的正文。
	genieNoLyrics = "NOT FOUND LYRICS"
	// genieHeaderLineMax:同步歌词开头最多看几行是不是歌名 / 歌手。
	genieHeaderLineMax = 3
	// genieTitleLineGapMs:正好在 0 毫秒、只有歌名的一行,下一句隔这么久以上才开始时算抬头(唱出来的第一句不会提前这么多)。
	genieTitleLineGapMs = 10000
	// genieHeaderTitleSimilarity:抬头「X - 歌手」里的 X 跟歌名逐字相似到这个比例以上算同一首(Genie 录入时的错别字)。
	genieHeaderTitleSimilarity = 0.8
	// genieNoneTTL:没拿到词的结论留多久。代价是 Genie 这段时间里补了词最多晚这么久看到。
	genieNoneTTL = 30 * time.Minute
)

var (
	genieMu    sync.Mutex
	genieCache = newLyricResultCache[genieResult]()
	// genieNoneCache:请求都问成了、没拿到词的结论(搜不到、都被闸拦下、取词都答了没有或只有罗马字),键同 genieCache。同 vibeNoneCache。
	genieNoneCache = newTTLCache[genieResult](genieNoneTTL, 1024)
)

// genieProvider 把 genieLyric 接到 LyricProvider 上。结果的源名由调度填(runLyricProvider)。
type genieProvider struct{ desc *ProviderDescriptor }

func (p genieProvider) Descriptor() *ProviderDescriptor { return p.desc }

func (p genieProvider) Resolve(ctx context.Context, q ProviderQuery, _ RoundEnv) SourceResult {
	r := genieLyric(ctx, q.Artist, q.SourceTitle, q.Album, q.DurationSecs)
	return SourceResult{lyr: r.lyrics, matchTitle: r.title, matchArtist: r.artist, matchAlbum: r.album, matchCover: r.cover, srcDur: r.durationSecs, plainOnly: r.plainOnly}
}

func genieLyric(ctx context.Context, artist, title, album string, durationSecs float64) genieResult {
	// 歌手为空(空白也算)不问:检索词只剩歌名,能过闸的只剩三角。
	if title == "" || strings.TrimSpace(artist) == "" {
		return genieResult{}
	}
	key := genieCacheKey(artist, title, album, durationSecs)
	genieMu.Lock()
	v, ok := genieCache.get(key)
	genieMu.Unlock()
	if ok && sameAskedDuration(v.askedSecs, durationSecs) {
		return v
	}
	if v, ok := genieNoneCache.get(key); ok && sameAskedDuration(v.askedSecs, durationSecs) {
		return v
	}

	ctx, sub := withLyricSubFetch(ctx)
	r := resolveGenieLyric(ctx, artist, title, album, durationSecs)
	// 有请求没问成的不缓存,见 lyricsubfetch.go。
	if !sub.complete(ctx) {
		return r
	}
	r.askedSecs = durationSecs
	if r.lyrics != "" {
		genieMu.Lock()
		genieCache.put(key, r)
		genieMu.Unlock()
	} else {
		genieNoneCache.put(key, r)
	}
	return r
}

// genieCacheKey:歌手|歌名|专辑,再加一位「本地时长知不知道」。时长决定挑哪几条(时长闸、时长分),不知道时长挑中的那份不能给
// 之后知道时长的那一轮用;具体秒数不进键,读数抖动之外的差别由 sameAskedDuration 管。同 vibeCacheKey。
func genieCacheKey(artist, title, album string, durationSecs float64) string {
	known := "0"
	if durationSecs > 0 {
		known = "1"
	}
	return artist + "|" + title + "|" + album + "|" + known
}

type genieText struct {
	Original string `json:"original"`
}

// genieSearchItem 是搜索结果里用得上的字段。
type genieSearchItem struct {
	SongID   int64     `json:"song_id"`
	Name     genieText `json:"song_name"`
	Artist   genieText `json:"artist_name"`
	Album    genieText `json:"album_name"`
	Duration struct {
		Time float64 `json:"time"`
	} `json:"duration"`
	ImagePath string `json:"image_path"`
	// Lyrics:纯文本歌词。没有同步歌词时就用它。
	Lyrics  string `json:"lyrics"`
	Service struct {
		Lyrics string `json:"lyrics_service_yn"`
	} `json:"service_available"`
}

func (it genieSearchItem) hasLyrics() bool { return it.Service.Lyrics == "Y" }

// genieSearch:查无时 songs 里 total 是 0、items 是空数组;songs 不在、或里面既没有 items 也没有 total 的是接口变了形状。
func genieSearch(ctx context.Context, query string) ([]genieSearchItem, error) {
	u := genieSearchURL + "?query=" + neturl.QueryEscape(query) + "&pg=1&pgsize=" + strconv.Itoa(genieSearchSize)
	var items []genieSearchItem
	err := genieGet(ctx, u, func(body []byte) bool {
		var out struct {
			SearchResult struct {
				Result struct {
					Songs *struct {
						Items []genieSearchItem `json:"items"`
						Total *int              `json:"total"`
					} `json:"songs"`
				} `json:"result"`
			} `json:"searchResult"`
		}
		if json.Unmarshal(body, &out) != nil {
			return false
		}
		songs := out.SearchResult.Result.Songs
		if songs == nil || songs.Items == nil && songs.Total == nil {
			return false
		}
		items = songs.Items
		return true
	})
	return items, err
}

// genieStatusError:Genie 回了非 200。曲目 ID 不存在时取词接口回 500,一律算没问成。
type genieStatusError int

func (e genieStatusError) Error() string { return fmt.Sprintf("status %d", int(e)) }

// genieGet 发一次 GET,200 应答体交给 parse 认形状(认得出返回 true)。被拒、变形的认法见 geniefailure.go 文件头。
func genieGet(ctx context.Context, u string, parse func(body []byte) bool) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return err
	}
	req.Header.Set("User-Agent", "curl/8.7.1")
	resp, err := doHTTPTracked(lyricHTTPClient(genieHTTPTimeout), req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		if genieRejectedStatus(resp.StatusCode) {
			genieReportRejected(req.URL)
		}
		return genieStatusError(resp.StatusCode)
	}
	raw, err := readLyricSourceBody(req, resp, lyricSourceResponseMaxBytes)
	if err != nil {
		// 空应答体是网关整体拒收(readLyricSourceBody 已记进接口熔断);读到一半断了线是没问成。
		if errors.Is(err, errLyricSourceEmptyAnswer) {
			genieSetLastFailure(lyricFailureReasonGenieRejected)
		}
		return err
	}
	if genieLooksLikeWebPage(raw) {
		genieReportRejected(req.URL)
		return errGenieRejected
	}
	if !parse(raw) {
		genieSetLastFailure(lyricFailureReasonGenieEndpointChanged)
		return errGenieEndpointChanged
	}
	genieReportAccepted(req.URL)
	return nil
}

// genieTryNextQuery:一条检索词没问成之后还问不问下一条。超时、断线、5xx 换一条检索词还可能问成;被拒、换了形状、429、出站闸没放行
// (errHostGuarded)、这一轮已结束时下一条也一样,不问。
func genieTryNextQuery(ctx context.Context, err error) bool {
	var se genieStatusError
	if errors.As(err, &se) && int(se) == http.StatusTooManyRequests {
		return false
	}
	return ctx.Err() == nil && !genieHostRefused(err) && !errors.Is(err, errHostGuarded)
}

// genieFetchSync 取一条曲目的同步歌词。答了没有(「NOT FOUND LYRICS」)时 lines 为空、err 为 nil。
func genieFetchSync(ctx context.Context, songID int64) ([]genieLine, error) {
	var lines []genieLine
	err := genieGet(ctx, genieLyricURL+"?songid="+strconv.FormatInt(songID, 10)+"&callback=GenieCallback", func(body []byte) bool {
		l, _, err := genieParseSyncLyric(string(body))
		lines = l
		return err == nil
	})
	return lines, err
}

// genieLine 是同步歌词的一句。
type genieLine struct {
	ms   int
	text string
}

// genieParseSyncLyric 解析取词接口的正文:`GenieCallback({"7340":"…","13110":"…"});`。没有同步歌词(「NOT FOUND LYRICS」)
// 时 found 为 false、err 为 nil;形状认不出来时返回 err。按起点排序。纯函数,便于单测。
func genieParseSyncLyric(body string) (lines []genieLine, found bool, err error) {
	s := strings.TrimSpace(body)
	if s == genieNoLyrics {
		return nil, false, nil
	}
	lp, rp := strings.Index(s, "("), strings.LastIndex(s, ")")
	if lp < 0 || rp <= lp {
		return nil, false, fmt.Errorf("genie lyric: unexpected body")
	}
	var m map[string]string
	if err := json.Unmarshal([]byte(s[lp+1:rp]), &m); err != nil {
		return nil, false, err
	}
	for k, v := range m {
		ms, err := strconv.Atoi(strings.TrimSpace(k))
		if err != nil || ms < 0 {
			continue
		}
		lines = append(lines, genieLine{ms, strings.TrimSpace(v)})
	}
	sort.Slice(lines, func(i, j int) bool { return lines[i].ms < lines[j].ms })
	return lines, len(lines) > 0, nil
}

// genieHeaderKeys:抬头比对用的写法(原样、去掉括号,都过 normLoose),去掉空的。
func genieHeaderKeys(forms ...string) map[string]bool {
	out := map[string]bool{}
	for _, f := range forms {
		for _, k := range []string{normLoose(f), normLoose(stripHeaderBrackets(f))} {
			if k != "" {
				out[k] = true
			}
		}
	}
	return out
}

// geniePrefixHeaderLines:开头几行里有多少行是歌名 / 歌手抬头(Genie 有时把这两行写在正文前头)。整行就是 Genie 自己给的
// 歌名或歌手(去掉括号、大小写和标点之后相同)、或者是「歌名 - 歌手」那种抬头才算,碰到第一句别的就停;这几行里至少有一行
// 是歌手名或「歌名 - 歌手」才去 —— 只有一行跟歌名相同的,可能就是唱出来的第一句。例外是那一行正好在 0 毫秒、下一句隔
// genieTitleLineGapMs 以上才开始:那是摆在开头的歌名,不是唱出来的。纯函数,便于单测。
func geniePrefixHeaderLines(lines []genieLine, name, artist string) int {
	key := func(s string) []string { return []string{normLoose(s), normLoose(stripHeaderBrackets(s))} }
	titleKeys, artistKeys := genieHeaderKeys(name, vibeSongTitle(name)), genieHeaderKeys(artist)
	// lone:只有歌名一行、正好在 0 毫秒、下一句隔得很久。
	lone := 0
	if len(lines) > 1 && lines[0].ms == 0 && lines[1].ms >= genieTitleLineGapMs {
		if ks := key(lines[0].text); titleKeys[ks[0]] || titleKeys[ks[1]] {
			lone = 1
		}
	}
	n, sure := 0, false
	for n < len(lines) && n < genieHeaderLineMax {
		ks := key(lines[n].text)
		switch {
		case artistKeys[ks[0]] || artistKeys[ks[1]] || looksLikeLyricHeaderLine(lines[n].text, name, artist):
			sure = true
		case titleKeys[ks[0]] || titleKeys[ks[1]]:
		default:
			if sure {
				return n
			}
			return lone
		}
		n++
	}
	if !sure {
		return lone
	}
	return n
}

// genieHeaderNamesOtherSong:开头几行里有一行是「X - 这条的歌手」(或「歌手 - X」),而 X 既不是这条的歌名、也不是本地歌名:
// 整份正文是另一首歌(Genie 把别的歌的词录在了这条下面,抬头写的是那首歌的名字)。X 跟歌名逐字相似到
// genieHeaderTitleSimilarity 以上的算同一首(录入时的错别字)。歌手那一侧要整段相同(去掉括号也算),正文里碰巧带「 - 」的句子
// 不会当成抬头。纯函数,便于单测。
func genieHeaderNamesOtherSong(lines []genieLine, name, artist, localTitle string) bool {
	artists := genieHeaderKeys(artist)
	for _, inner := range parentheticalSegments(artist) {
		for k := range genieHeaderKeys(inner) {
			artists[k] = true
		}
	}
	sameSong := func(x string) bool {
		if lyricTitleAccepted(x, name) || lyricTitleAccepted(x, vibeSongTitle(name)) || lyricTitleAccepted(x, localTitle) {
			return true
		}
		xs := normLoose(stripHeaderBrackets(x))
		for _, t := range []string{name, vibeSongTitle(name), localTitle} {
			if xs != "" && runeSimilarity(xs, normLoose(stripHeaderBrackets(t))) >= genieHeaderTitleSimilarity {
				return true
			}
		}
		return false
	}
	isArtist := func(s string) bool {
		for k := range genieHeaderKeys(s) {
			if artists[k] {
				return true
			}
		}
		return false
	}
	for i := 0; i < len(lines) && i < genieHeaderLineMax; i++ {
		left, right, ok := strings.Cut(lines[i].text, " - ")
		if !ok || strings.TrimSpace(left) == "" || strings.TrimSpace(right) == "" {
			continue
		}
		if isArtist(right) && !sameSong(left) || isArtist(left) && !sameSong(right) {
			return true
		}
	}
	return false
}

// genieBacktickRe:夹在两个字母之间的反引号。Genie 的英文歌词常拿它当撇号(「We`re」)。
var genieBacktickRe = regexp.MustCompile("(\\pL)`(\\pL)")

// genieFixApostrophes 把字母之间的反引号换回撇号。纯函数,便于单测。
func genieFixApostrophes(s string) string {
	if !strings.Contains(s, "`") {
		return s
	}
	// 连着两处(「a`b`c」)时第二处的前一个字母被第一处的匹配吃掉,再换一遍。
	return genieBacktickRe.ReplaceAllString(genieBacktickRe.ReplaceAllString(s, "$1'$2"), "$1'$2")
}

// genieBuildLRC 把同步歌词拼成 LRC,去掉开头的歌名 / 歌手行,字母之间的反引号换回撇号。空句写成只有时间戳的行(一句唱完、
// 后面是间奏)。起点原样用,别按源加固定偏移:Genie 多数歌偏早、少数准或偏晚,整体后移会把那部分推成歌词晚于人声(09 章决策 294)。
func genieBuildLRC(lines []genieLine, name, artist string) string {
	lines = lines[geniePrefixHeaderLines(lines, name, artist):]
	var b strings.Builder
	for _, l := range lines {
		b.WriteString(formatLRCStamp(l.ms) + genieFixApostrophes(l.text) + "\n")
	}
	return b.String()
}

// genieCoverURL:搜索结果的 `image_path` 是站内路径(600×600 那一档),拼上图片主机。
func genieCoverURL(path string) string {
	path = strings.TrimSpace(path)
	if !strings.HasPrefix(path, "/") {
		return ""
	}
	return genieImageBase + path
}

// genieCandidateScore 给一条搜索结果打分,越高越像本地这首;负数 = 淘汰。口径同 vibeCandidateScore。纯函数,便于单测。
func genieCandidateScore(item genieSearchItem, artist, title, album string, durationSecs float64) int {
	if !item.hasLyrics() {
		return -1
	}
	name := vibeSongTitle(item.Name.Original)
	if !lyricTitleAccepted(name, title) {
		return -1
	}
	d := item.Duration.Time
	if !lyricSourceArtistMatches(item.Artist.Original, artist) &&
		!lyricRecordingTriangleMatchesGuarded(name, item.Album.Original, item.Artist.Original, d, title, album, artist, durationSecs) {
		return -1
	}
	if versionTagsRejected(artist, title, album, durationSecs, item.Artist.Original, name, item.Album.Original, d) ||
		genieVersionMismatch(title, album, item.Name.Original, item.Album.Original) {
		return -1
	}
	score := 100
	if durationSecs > 0 && d > 0 {
		if !sourceDurationFits(durationSecs, d) || math.Abs(d-durationSecs) > genieMaxDurationDiffSecs {
			return -1
		}
		score += int((1 - math.Abs(d-durationSecs)/durationSecs) * 50)
	}
	return score
}

// genieVersionWords:Genie 曲库常见、共用版本闸(versionTagsMismatch)不认的版本写法,键是规范名,值是小写词元写法。只看括号段和
// 最后一个「 - 」之后,同 titleVersionTags。只在 Genie 的挑选里用(genieVersionMismatch);加进共用词表会改掉别的源的版本判定,
// 见 09 章决策 485。
var genieVersionWords = map[string][]string{
	"sped up":       {"sped up", "speed up", "speedup"},
	"piano ver":     {"piano ver", "piano version"},
	"orchestra ver": {"orchestra ver", "orchestra version"},
	"band ver":      {"band ver", "band version"},
	"drama ver":     {"drama ver", "drama version"},
}

// genieMRWords:伴奏(MR)的写法。只认一段里的第一个或最后一个词(「(MR 원키)」「(멜로디MR)」),「(feat. Mr. Big)」里的不算。
var genieMRWords = map[string]bool{"mr": true, "멜로디mr": true}

// genieLiveTailWords:不带括号的「Live」后面跟着这些词(或什么都不跟、或跟着数字)时算现场录音(「… Live Part.1」)。
var genieLiveTailWords = map[string]bool{"part": true, "vol": true}

// genieVersionTokens:小写、按字母数字切开的词元。
func genieVersionTokens(s string) []string {
	return strings.FieldsFunc(strings.ToLower(s), func(r rune) bool { return !unicode.IsLetter(r) && !unicode.IsDigit(r) })
}

// genieVersionTags 收这几个字段里的 Genie 版本词(genieVersionWords 的键,外加 mr、live)。写着「실황」(现场录音)的算 live,在哪都算
// (共用版本闸不认它);「live」这个词只认括号外、最后一个「 - 」之前那段,而且要是最后一个词、或后面紧跟 part / vol / 数字 ——
// 专辑名常把它写在括号外(「… Live Part.1」);「Live and Let Die」这种开头、中间的 live 不算。括号段和「 - 」之后的 live 由共用版本闸
// 认,比的时候并进来(genieRecordingVersionTags)。
func genieVersionTags(fields ...string) map[string]bool {
	out := map[string]bool{}
	for _, f := range fields {
		segs := parentheticalSegments(f)
		if i := strings.LastIndex(f, " - "); i >= 0 {
			segs = append(segs, f[i+len(" - "):])
		}
		for _, seg := range segs {
			toks := genieVersionTokens(seg)
			if len(toks) > 0 && (genieMRWords[toks[0]] || genieMRWords[toks[len(toks)-1]]) {
				out["mr"] = true
			}
			joined := " " + strings.Join(toks, " ") + " "
			for key, forms := range genieVersionWords {
				for _, w := range forms {
					if strings.Contains(joined, " "+w+" ") {
						out[key] = true
					}
				}
			}
		}
		body := stripParens(f)
		if i := strings.LastIndex(body, " - "); i >= 0 {
			body = body[:i]
		}
		if strings.Contains(f, "실황") {
			out["live"] = true
		}
		toks := genieVersionTokens(body)
		for i, w := range toks {
			if w != "live" {
				continue
			}
			if i == len(toks)-1 || genieLiveTailWords[toks[i+1]] || toks[i+1][0] >= '0' && toks[i+1][0] <= '9' {
				out["live"] = true
			}
		}
	}
	return out
}

// genieRecordingVersionTags:genieVersionTags 再并上共用版本闸认出的 live(recordingVersionTags)。live 两边按同一个并集比:一边写在
// 括号里(「怪物 (Live)」)、一边写在括号外(专辑「The Easy Ride Live」)的现场版不会判成两样。
func genieRecordingVersionTags(title, album string) map[string]bool {
	out := genieVersionTags(title, album)
	if recordingVersionTags(title, album)["live"] {
		out["live"] = true
	}
	return out
}

// genieVersionMismatch:本地(歌名 + 专辑)和候选(歌名 + 专辑)带的 Genie 版本词不一样。两边对称比:本地也带同一个词的不算。
func genieVersionMismatch(localTitle, localAlbum, candTitle, candAlbum string) bool {
	return !maps.Equal(genieRecordingVersionTags(localTitle, localAlbum), genieRecordingVersionTags(candTitle, candAlbum))
}

// resolveGenieLyric:检索词的顺序同 resolveVibeLyric(「歌名 第一位歌手」→ 只按歌名 → 歌名被清理过时按原样),前一条有过闸的
// 就不发下一条;一条检索词没问成时记下没问成、照样问下一条(genieTryNextQuery),被拒、换了形状、限流时整轮停。过闸的按分数
// 从高到低逐条取词,第一份能用的同步歌词就交、后面的不再取。不能用的同步歌词:本地歌名、歌手或专辑带汉字或假名,而这份一个
// 中日韩字都没有(拼音、罗马音,lyricsLookRomanized,纯文本同样判);抬头写着另一首歌(genieHeaderNamesOtherSong,纯文本也不用)。
// 都没有能用的同步歌词时交名次最高、带纯文本的那条(含取词没问成的那条)。取词被拒、换了形状时后面的也不再取。
func resolveGenieLyric(ctx context.Context, artist, title, album string, durationSecs float64) genieResult {
	type scoredItem struct {
		item  genieSearchItem
		score int
	}
	qTitle := vibeQueryText(lyricQueryTitle(title))
	queries := vibeQueries(qTitle, strings.TrimSpace(qTitle+" "+vibeQueryText(firstCreditedArtist(artist))),
		strings.TrimSpace(lyricQueryTitle(title)))
	var candidates []scoredItem
	for _, q := range queries {
		items, err := genieSearch(ctx, q)
		if err != nil {
			noteLyricSubFetchFailure(ctx)
			if !genieTryNextQuery(ctx, err) {
				return genieResult{}
			}
			continue
		}
		for _, it := range items {
			if it.SongID == 0 {
				continue
			}
			if s := genieCandidateScore(it, artist, title, album, durationSecs); s >= 0 {
				candidates = append(candidates, scoredItem{it, s})
			}
		}
		if len(candidates) > 0 {
			break
		}
	}
	if len(candidates) == 0 {
		return genieResult{}
	}
	sort.SliceStable(candidates, func(i, j int) bool { return candidates[i].score > candidates[j].score })
	if len(candidates) > genieMaxCandidatesToFetch {
		candidates = candidates[:genieMaxCandidatesToFetch]
	}

	result := func(it genieSearchItem) genieResult {
		return genieResult{title: vibeSongTitle(it.Name.Original), artist: it.Artist.Original, album: it.Album.Original,
			cover: genieCoverURL(it.ImagePath), durationSecs: it.Duration.Time}
	}
	hanKanaLocal := false
	for _, f := range []string{title, artist, album} {
		hanKanaLocal = hanKanaLocal || containsHan(f) || containsKana(f)
	}
	var plain *genieResult
	keepPlain := func(it genieSearchItem) {
		if text := strings.TrimSpace(it.Lyrics); plain == nil && text != "" && !(hanKanaLocal && lyricsLookRomanized(text)) {
			r := result(it)
			r.lyrics, r.plainOnly = genieFixApostrophes(text), true
			plain = &r
		}
	}
	for _, c := range candidates {
		lines, err := genieFetchSync(ctx, c.item.SongID)
		if err != nil {
			noteLyricSubFetchFailure(ctx)
			keepPlain(c.item)
			if genieHostRefused(err) {
				break
			}
			continue
		}
		if genieHeaderNamesOtherSong(lines, c.item.Name.Original, c.item.Artist.Original, title) {
			log.Printf("genie: %d starts with another song's title, skipping it", c.item.SongID)
			continue
		}
		lrc := genieBuildLRC(lines, c.item.Name.Original, c.item.Artist.Original)
		if isTimedLRC(lrc) && hanKanaLocal && lyricsLookRomanized(lrc) {
			log.Printf("genie: %d has no CJK characters for a Chinese or Japanese song, skipping it (romanized lyrics)", c.item.SongID)
			lrc = ""
		}
		if isTimedLRC(lrc) {
			r := result(c.item)
			r.lyrics = lrc
			return r
		}
		keepPlain(c.item)
	}
	if plain != nil {
		return *plain
	}
	return genieResult{}
}
