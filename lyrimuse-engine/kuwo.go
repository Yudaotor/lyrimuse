package main

import (
	"context"
	"encoding/json"
	"fmt"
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
)

// kuwoLyric 是歌词第八个候选来源(酷我音乐,非官方接口:搜索→按元数据重新打分排序→
// 并发拉前几条歌词→挑第一份真同步的)。接口契约从一份公开的第三方开源实现
// 逆向出来,用 curl 实测两个端点全部验证过——
// 不是照抄一份没验证过的第三方代码,是照抄一份**验证过真能用**的接口契约。
//
// 搜索请求必须带 `vipver=1`:不带时接口把需要会员的曲目整批滤掉,原版录音室版本几乎都在其中,
// 剩下的只有 DJ 版 / 翻唱 / Live 片段 / 伴奏 / 用户上传(见 09 章决策 131)。带上之后原版通常排第一,
// 但同一批结果里照样夹着 Live / 伴奏 / 翻唱,所以不能像 kugou/lrclib 那样"搜到第一条通过身份校验的
// 就收工"——先给全部候选按标题/歌手/时长重新打分排序(kuwoCandidateScore),再挑分数最高的几条
// **并发**拉歌词,第一份真的带同步时间戳的才采纳。能不能真的采纳最终仍由 enrich.go 的
// scoreLyricCandidateDetailed 把关,这里只负责"尽力挑一份靠谱候选给下游"。
//
// 网页端 lyric 接口只回 {time, lineLyric} 的逐行歌词;外文歌的中文译文烘在这份正文里(译文行挂在
// 下一句原文的时间戳上),由 enrich.go 候选装配前的 adoptBakedTranslation 摘出来接到译文轨。逐字另走
// 客户端的 lrcx 接口,只给选中的那一条拉(kuwolrcx.go)。定位跟 amll/lyricfind 一样,是覆盖率有限的
// "锦上添花"兜底档,不是主力源,顺序优先的默认顺序里排在末尾(ProviderDescriptor.DefaultPriorityRank)。
//
// 合规提醒:`search.kuwo.cn/r.s` 和 `kuwo.cn/openapi/...` 都是网页端
// 接口、非公开 API 文档,这类接口"可能随时失效、
// 要求验证码或发生变更"——跟 amllttml.go 是同一类风险,不是新引入
// 一种风险类别。healthcheck 走的是 enabledLyricSourceNames()(登记表里
// 开着的联网源),这个源接进去之后会被健康检查自动覆盖,不需要单独接线。
type kuwoResult struct {
	lyrics, title, artist, album string
	// yrc:同一首歌的逐字轨(kuwolrcx.go),拉不到就是空串。已去掉烘入的译文行。
	yrc string
	// durationSecs:酷我搜索结果自报的这首歌时长(秒),0=没给/解析不动。透传用,
	// 见 lyricCandidate.sourceReportedDurationSecs。
	durationSecs float64
	// cover:加。搜索结果自带 web_albumpic_short,不用像 kugou 那样再多发
	// 一次请求——见 kuwoCoverURL。拿不到就留空,交给 enrich.go 的 coverOrFallback
	// 退到 Apple 封面。
	cover string
	// rid:酷我自己的曲目 id(纯数字),只有本地命中时才填(kuwolocal.go、bodianlocal.go)。
	rid string
	// fromLocalClient:这份来自客户端为在放的这一版落盘的歌词、文件名精确命中,身份可信,见 lyricSourceResult.identityFromLocalClient。
	fromLocalClient bool
	// onDevice:正文读自酷我、波点客户端落盘的歌词(kuwoOnDeviceLyric),宽松命中也算。见 lyricSourceResult.onDevice。
	onDevice bool
	// machineGenerated:原文是机器生成的(kuwoMachineMark)。透传给 lyricSourceResult.machineGenerated。
	machineGenerated bool
	// askedSecs:进缓存时这一问带的本地时长,命中条件见 sameAskedDuration。不是结果的一部分。
	askedSecs float64
}

var (
	kuwoMu    sync.Mutex
	kuwoCache = newLyricResultCache[kuwoResult]()
	// kuwoNoneCache:请求都问成了、没拿到词的结论(查无此歌、有曲无词),键同 kuwoCache。同酷狗的 kugouNoneCache。
	kuwoNoneCache = newTTLCache[kuwoResult](kuwoNoneTTL, 1024)
)

// kuwoNoneTTL:没拿到词的结论留多久。代价是酷我这段时间里补了词最多晚这么久看到。
const kuwoNoneTTL = 30 * time.Minute

// kuwoProvider 把 kuwoLyric 接到 LyricProvider 上,两个产出点(Resolve、ResolveOffline)都经 kuwoSourceResult 摊平。
type kuwoProvider struct{ desc *ProviderDescriptor }

func (p kuwoProvider) Descriptor() *ProviderDescriptor { return p.desc }

// DiagnosedFailure:最近一次请求被拒(401 / 403 / 451,或 getlyric 的拒绝码,见 kuwoReportRejected)时交 kuwo_rejected,之后任何
// 一个接口正常答了就清掉。
func (p kuwoProvider) DiagnosedFailure() string { return kuwoLastFailureNow() }

func (p kuwoProvider) Resolve(ctx context.Context, q ProviderQuery, _ RoundEnv) SourceResult {
	return kuwoSourceResult(kuwoLyric(ctx, q.Artist, q.SourceTitle, q.Album, q.DurationSecs))
}

// ResolveOffline:熔断冷却时只读客户端落盘的那份歌词(kuwoOnDeviceLyric),不发请求,也不为封面去搜。
func (p kuwoProvider) ResolveOffline(q ProviderQuery) (SourceResult, bool) {
	r, ok := kuwoOnDeviceLyric(q.Artist, q.SourceTitle, q.DurationSecs)
	if !ok {
		return SourceResult{}, false
	}
	return kuwoSourceResult(r), true
}

func kuwoLyric(ctx context.Context, artist, title, album string, durationSecs float64) kuwoResult {
	// 歌手空着不发请求:歌手闸在本地歌手为空时一律不过,搜了也挑不出来;本地落盘那条的索引键也要歌手。
	if title == "" || strings.TrimSpace(artist) == "" {
		return kuwoResult{}
	}
	key := kuwoCacheKey(artist, title, album, durationSecs)
	kuwoMu.Lock()
	cachedResult, cached := kuwoCache.get(key)
	kuwoMu.Unlock()
	cached = cached && sameAskedDuration(cachedResult.askedSecs, durationSecs)
	// 缓存那份是搜来的、这一轮是在放的这首时先问本地,见 playingRoundWantsLocalIdentity。
	if cached && (cachedResult.fromLocalClient || !playingRoundWantsLocalIdentity(ctx)) {
		return cachedResult
	}
	// 没拿到词的结论排在本地落盘之后:本地有这首就用本地那份。
	none, noneCached := kuwoNoneCache.get(key)
	noneCached = noneCached && sameAskedDuration(none.askedSecs, durationSecs)

	// 先问酷我、波点客户端自己落盘的歌词(kuwolocal.go、bodianlocal.go):命中就省掉搜索和取词,拿到的是它为在放的这一版写的那一份;
	// 没带封面的(酷我的都不带)只为封面再搜一次(kuwoLocalCoverURL)。没命中照常走网络。
	ctx, sub := withLyricSubFetch(ctx)
	r, ok := kuwoOnDeviceLyric(artist, title, durationSecs)
	if ok {
		if r.cover == "" {
			r.cover = kuwoLocalCoverURL(ctx, artist, title, r.rid)
		}
	} else if cached {
		return cachedResult
	} else if noneCached {
		return none
	} else {
		r = resolveKuwoLyric(ctx, artist, title, album, durationSecs)
	}
	// 有请求没问成的不缓存,见 lyricsubfetch.go。
	if !sub.complete(ctx) {
		return r
	}
	r.askedSecs = durationSecs
	if r.lyrics != "" {
		kuwoMu.Lock()
		kuwoCache.put(key, r)
		kuwoMu.Unlock()
	} else {
		kuwoNoneCache.put(key, r)
	}
	return r
}

// kuwoCacheKey:artist|title|album 再加一位「本地时长知不知道」。时长决定挑哪几条(kuwoCandidateScore 的时长闸和时长分)、
// 采纳哪一名(kuwoPickFetchedRank 按末句对曲长),不知道时长挑中的那份不能给之后知道时长的那一轮用。具体秒数不进键,
// 读数抖动之外的差别由 sameAskedDuration 管。同酷狗的 kugouCacheKey。见 09 章决策 440。
func kuwoCacheKey(artist, title, album string, durationSecs float64) string {
	known := "0"
	if durationSecs > 0 {
		known = "1"
	}
	return artist + "|" + title + "|" + album + "|" + known
}

// kuwoSearchItem 只挑了搜索响应里用得上的字段(实测响应结构核实过)。
type kuwoSearchItem struct {
	MusicRID string `json:"MUSICRID"` // 形如 "MUSIC_150350148",取 '_' 之后作 musicId
	SongName string `json:"SONGNAME"`
	Artist   string `json:"ARTIST"`
	Album    string `json:"ALBUM"`    // 经常为空串
	Duration string `json:"DURATION"` // 字符串秒数,偶尔是 "m:ss"(见 kuwoDurationSecs)
	// AlbumID:酷我的专辑 id,一般是字符串;按原样留着,用时过 rawDigitsID(kuwospoken.go)。
	AlbumID json.RawMessage `json:"ALBUMID"`
	// WebAlbumPicShort:封面字段,形如 "120/38/70/3416909732.jpg"——
	// 首段是尺寸,见 kuwoCoverURL。
	WebAlbumPicShort string `json:"web_albumpic_short"`
}

// kuwoCoverURL 把搜索结果自带的 web_albumpic_short(形如
// "120/38/70/3416909732.jpg",首段是像素尺寸)拼成能直接访问的封面 URL,首段换成 0 拿原图
// (实测 2048;填具体像素数会按要求缩放)。拿不到就返回空串,不是错误。
func kuwoCoverURL(short string) string {
	short = strings.TrimSpace(short)
	if short == "" {
		return ""
	}
	if parts := strings.SplitN(short, "/", 2); len(parts) == 2 {
		short = "0/" + parts[1]
	}
	return "https://img1.kuwo.cn/star/albumcover/" + short
}

// kuwoSearch 请求搜索端点(Referer 必须是 www.kuwo.cn,跟歌词端点的 Referer 不同,
// 见 kuwoFetchLyric 那边——写错会被拒)。`vipver=1` 不能去掉,见文件头注。
func kuwoSearch(ctx context.Context, artist, title string) ([]kuwoSearchItem, error) {
	// 搜索词里歌名带编号时去掉带编号的那几层,见 lyricQueryTitle。
	q := strings.TrimSpace(lyricQueryTitle(title) + " " + artist)
	var items []kuwoSearchItem
	err := tryEach(ctx, kuwoSearchEndpoints, func(endpoint string) error {
		got, err := kuwoSearchAt(ctx, endpoint, q)
		if err == nil {
			items = got
		}
		return err
	})
	return items, err
}

func kuwoSearchAt(ctx context.Context, endpoint, q string) ([]kuwoSearchItem, error) {
	u := endpoint + "?all=" + neturl.QueryEscape(q) +
		"&ft=music&itemset=web_2013&client=kt&pn=0&rn=10&rformat=json&encoding=utf8&pcjson=1&vipver=1"
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Referer", "https://www.kuwo.cn/")
	req.Header.Set("User-Agent", "Mozilla/5.0")
	resp, err := doHTTPTracked(lyricHTTPClient(kuwoHTTPTimeout), req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if err := kuwoCheckStatus(req, resp); err != nil {
		return nil, err
	}
	var out struct {
		Abslist []kuwoSearchItem `json:"abslist"`
	}
	if err := decodeLyricSourceJSON(req, resp, lyricSourceResponseMaxBytes, &out); err != nil {
		return nil, err
	}
	kuwoReportAccepted(req.URL)
	return out.Abslist, nil
}

// kuwoMusicID 从 "MUSIC_150350148" 这种 MUSICRID 里取出 '_' 之后的数字部分,拿不到
// 返回空串。纯函数,便于单测。
func kuwoMusicID(rid string) string {
	idx := strings.LastIndex(rid, "_")
	if idx < 0 || idx == len(rid)-1 {
		return ""
	}
	return rid[idx+1:]
}

// kuwoDurationSecs 解析酷我搜索结果的 DURATION 字段——绝大多数是纯秒数字符串,
// 交接文档提到偶尔可能是 "m:ss",两种都兼容,解析不动返回 0
// (0 = 该项不参与打分,跟别的源自报时长的约定一致)。纯函数,便于单测。
func kuwoDurationSecs(s string) float64 {
	s = strings.TrimSpace(s)
	if s == "" {
		return 0
	}
	if v, err := strconv.ParseFloat(s, 64); err == nil && v >= 0 {
		return v
	}
	parts := strings.Split(s, ":")
	if len(parts) != 2 {
		return 0
	}
	m, errM := strconv.Atoi(parts[0])
	sec, errS := strconv.ParseFloat(parts[1], 64)
	if errM != nil || errS != nil || m < 0 || sec < 0 {
		return 0
	}
	return float64(m)*60 + sec
}

// kuwoLyricLine 是歌词响应 data.lrclist 数组的一个元素。
type kuwoLyricLine struct {
	Time      string `json:"time"`      // 秒数字符串,如 "9.28"
	LineLyric string `json:"lineLyric"` // 这一行歌词正文
}

// kuwoFetchLyric 请求歌词端点(Referer 必须是 kuwo.cn,不是 www.kuwo.cn——两个端点
// 各自要求不同的 Referer,写死同一个会被其中一个拒掉)。
// 查无时 `code` 是 200、data 为空或 lrclist 是空数组,按"空列表"处理;出错(参数错误之类)也回 HTTP 200,
// 但 `code` 不是 200(实测 -1、success=false),按没问成算:换主机,都不行时退到 mlyric。
// 三个主机都没问成时退到 mlyric.kuwo.cn 的 lrcx=0(另一个主机上的同一份逐行歌词,见 kuwoFetchMobiLRC);
// 查无(空列表)不退。退到 mlyric 时那份 LRC 带着标签行,机器生成标记从它认(kuwoMachineMark);网页端那份认不出。
func kuwoFetchLyric(ctx context.Context, musicID string) ([]kuwoLyricLine, kuwoMachineMark, error) {
	var lines []kuwoLyricLine
	err := tryEach(ctx, kuwoLyricBases, func(base string) error {
		got, err := kuwoFetchLyricAt(ctx, base, musicID)
		if err == nil {
			lines = got
		}
		return err
	})
	if err != nil && ctx.Err() == nil {
		if lrc, mobiErr := kuwoFetchMobiLRC(ctx, musicID); mobiErr == nil {
			return kuwoLyricLinesFromLRC(lrc), kuwoMachineMarkOf(lrc), nil
		}
	}
	return lines, kuwoMachineMark{}, err
}

// kuwoLyricLinesFromLRC 把 mlyric 给的标准 LRC 拆回 {time, lineLyric},好跟网页端那份走同一个
// kuwoBuildLRC。没有时间戳的行([ti:] 这类标签)丢掉;一行多个时间戳的按每个时间戳各出一行。纯函数,便于单测。
func kuwoLyricLinesFromLRC(lrc string) []kuwoLyricLine {
	var out []kuwoLyricLine
	for _, line := range splitLyricLines(lrc) {
		stamps := lrcTimestampCaptureRe.FindAllStringSubmatchIndex(line, -1)
		end := 0
		var secs []float64
		for _, m := range stamps {
			if strings.TrimSpace(line[end:m[0]]) != "" {
				break
			}
			mm, _ := strconv.Atoi(line[m[2]:m[3]])
			ss, _ := strconv.Atoi(line[m[4]:m[5]])
			frac := 0.0
			if m[6] >= 0 {
				frac, _ = strconv.ParseFloat("0."+line[m[6]:m[7]], 64)
			}
			secs = append(secs, float64(mm*60+ss)+frac)
			end = m[1]
		}
		for _, s := range secs {
			out = append(out, kuwoLyricLine{Time: strconv.FormatFloat(s, 'f', 3, 64), LineLyric: line[end:]})
		}
	}
	return out
}

// kuwoFetchLyricAt 的 Referer 跟着主机走(kuwo.cn 配 kuwo.cn、www 配 www,实测各自都通)。
func kuwoFetchLyricAt(ctx context.Context, base, musicID string) ([]kuwoLyricLine, error) {
	u := base + "/openapi/v1/www/lyric/getlyric?musicId=" + neturl.QueryEscape(musicID)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Referer", base+"/")
	req.Header.Set("User-Agent", "Mozilla/5.0")
	resp, err := doHTTPTracked(lyricHTTPClient(kuwoHTTPTimeout), req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if err := kuwoCheckStatus(req, resp); err != nil {
		return nil, err
	}
	var out struct {
		Code int `json:"code"`
		Data struct {
			LrcList []kuwoLyricLine `json:"lrclist"`
		} `json:"data"`
	}
	if err := decodeJudgedLyricSourceJSON(req, resp, lyricSourceResponseMaxBytes, &out); err != nil {
		return nil, err
	}
	if out.Code != 200 {
		kuwoReportRejected(req.URL)
		return nil, fmt.Errorf("getlyric code %d: %w", out.Code, errKuwoRejected)
	}
	kuwoReportAccepted(req.URL)
	return out.Data.LrcList, nil
}

// kuwoNormalizeTime 把"秒数字符串"(如 "9.28")转成标准 LRC 的 "mm:ss.xx"——照抄
// 第三方实现的 normalize_time 算法(交接文档第 2 节),第二个返回值标"这一行是否
// 解析成功",解析不动的行由调用方跳过、不拼进 LRC(时间戳缺失/乱码的行留在 LRC 里
// 只会破坏后续行的时间轴,不如直接丢弃这一行,损失的只是那一行文字)。纯函数,
// 便于单测。
func kuwoNormalizeTime(raw string) (string, bool) {
	s, err := strconv.ParseFloat(strings.TrimSpace(raw), 64)
	if err != nil {
		return "", false
	}
	if s < 0 {
		s = 0
	}
	return fmt.Sprintf("%02d:%05.2f", int(s/60), math.Mod(s, 60)), true
}

// kuwoBuildLRC 把歌词行数组拼成标准逐行 LRC 文本。跳过时间戳解析不动、或者去空白后
// 正文为空的行(交接文档第 2 节)。纯函数,便于单测。
func kuwoBuildLRC(lines []kuwoLyricLine) string {
	var b strings.Builder
	for _, l := range lines {
		ts, ok := kuwoNormalizeTime(l.Time)
		if !ok {
			continue
		}
		text := strings.TrimSpace(l.LineLyric)
		if text == "" {
			continue
		}
		b.WriteString("[" + ts + "]" + text + "\n")
	}
	return b.String()
}

// kuwoCandidateScore 给一条搜索结果打分,分数越高越像本地这首歌;返回负数表示直接
// 淘汰(不进后续候选)。**必须自己重新排序**,不能信酷我搜索接口自己给的顺序——见
// 文件头注"搜索排序完全不可信"那段实测。曲名/歌手用跟别的源完全一致的判定函数
// (lyricTitleAccepted/lyricSourceArtistMatches/versionTagsMismatch),不为这一个源
// 另起一套更松的规则。纯函数,便于单测。
func kuwoCandidateScore(item kuwoSearchItem, artist, title, album string, durationSecs float64) int {
	name := kuwoSongTitle(item.SongName)
	if !lyricTitleAccepted(name, title) && !titleFeatGuestCovered(name, title, artist) {
		return -1
	}
	// 酷我只有这一道歌手闸,没有别的源那种「歌手名包含」的宽松档:它常把「邓紫棋」写成「G.E.M.邓紫棋」、「小宇 宋念宇」写成
	// 「小宇-宋念宇」,见 artistNameFormMatches。歌手写法对不上(「回春丹乐队」「七叔（叶泽浩）」)时,同名、专辑对得上、时长差 1%
	// 以内的照样认,同网易云、酷狗等的兜底(lyricRecordingTriangleMatchesGuarded),见 09 章决策 440。
	if !lyricSourceArtistMatches(item.Artist, artist) && !artistNameFormMatches(item.Artist, artist) &&
		!lyricRecordingTriangleMatchesGuarded(name, item.Album, item.Artist, kuwoDurationSecs(item.Duration), title, album, artist, durationSecs) {
		return -1
	}
	if versionTagsRejected(artist, title, album, durationSecs, item.Artist, name, item.Album, kuwoDurationSecs(item.Duration)) {
		return -1
	}
	score := 100
	if durationSecs > 0 {
		d := kuwoDurationSecs(item.Duration)
		if d <= 0 {
			return score // 时长未知,没法比对,不额外加分也不扣分
		}
		// 时长闸用打分层判「另一次录音」的同一把尺子(sourceDurationFits,差超 12%、分母取较长的),同酷狗、QQ 的挑选。
		// 见 09 章决策 441。
		if !sourceDurationFits(durationSecs, d) {
			return -1
		}
		score += int((1 - math.Abs(d-durationSecs)/durationSecs) * 50)
	}
	return score
}

// kuwoPromoSuffixRe:酷我歌名后面拼的宣传后缀「-《作品名》用途」(「抓狂-《最后一战3》XBOX360游戏主题曲」
// 「能不能勇敢说爱-《公主小妹》电视剧插曲」),别的源把这类信息放在括号里或干脆不写。
var kuwoPromoSuffixRe = regexp.MustCompile(`^(.*\S)\s*-\s*《[^》]+》.*$`)

// kuwoOriginalSingerRe:翻唱曲的说明尾段「原唱：某某」。
var kuwoOriginalSingerRe = regexp.MustCompile(`^原唱\s*[:：]`)

// kuwoSongTitle 去掉酷我拼在歌名后面的说明尾段,打分与返回的歌名都用它:kuwoPromoSuffixRe 那种;最后一个「-」后面的尾段带
// 书名号、宣传语标志词(promoTitleTailRe,「花田错-Sony Ericsson W900i 广告主题曲」)或以「原唱：」开头的。尾段里有版本词
// (titleVersionTags,「阿姆斯壮 (Live)-天堂的五个朋友 07 Epic Mixing」)或前面剥空了的不动:「月食-下雨版」「E-Lover」本身就是歌名。
// 纯函数,便于单测。见 09 章决策 280。
func kuwoSongTitle(name string) string {
	if m := kuwoPromoSuffixRe.FindStringSubmatch(name); m != nil {
		return m[1]
	}
	i := strings.LastIndex(name, "-")
	if i <= 0 {
		return name
	}
	head, tail := strings.TrimSpace(name[:i]), strings.TrimSpace(name[i+1:])
	if head == "" || tail == "" || len(titleVersionTags("("+tail+")")) > 0 {
		return name
	}
	if strings.Contains(tail, "《") || promoTitleTailRe.MatchString(tail) || kuwoOriginalSingerRe.MatchString(tail) {
		return head
	}
	return name
}

// kuwoMaxCandidatesToFetch 是通过身份校验后最多并发拉歌词的候选数——交接文档建议
// "取前 5 条并发拉",不是全部 10 条都拉:身份校验已经淘汰了明显不对的,剩下的候选里
// "有没有真同步歌词"才是筛不掉的那道门,拉太多条只是白耗网络,5 条足够覆盖实测产出率
// (海阔天空 5 中 4、平凡之路 5 中 3)。
const kuwoMaxCandidatesToFetch = 5

// kuwoRankItems:搜索结果里过了 kuwoCandidateScore 的条目,按分数从高到低排,最多 kuwoMaxCandidatesToFetch 条。
// 稳定排序:分数相同时专辑对得上的(albumScore)在前,再相同保留搜索结果原有的先后顺序,不引入运行间的随机性。
// 酷我同一首常有几条时长一样的条目,搜索顺序不可信,见 09 章决策 280。
func kuwoRankItems(items []kuwoSearchItem, artist, title, album string, durationSecs float64) []kuwoSearchItem {
	type scoredItem struct {
		item  kuwoSearchItem
		score int
		album int
	}
	var scored []scoredItem
	for _, it := range items {
		if it.MusicRID == "" {
			continue
		}
		if s := kuwoCandidateScore(it, artist, title, album, durationSecs); s >= 0 {
			scored = append(scored, scoredItem{it, s, albumScore(it.Album, album)})
		}
	}
	sort.SliceStable(scored, func(i, j int) bool {
		if scored[i].score != scored[j].score {
			return scored[i].score > scored[j].score
		}
		return scored[i].album > scored[j].album
	})
	if len(scored) > kuwoMaxCandidatesToFetch {
		scored = scored[:kuwoMaxCandidatesToFetch]
	}
	out := make([]kuwoSearchItem, len(scored))
	for i, s := range scored {
		out[i] = s.item
	}
	return out
}

// resolveKuwoLyric:①搜索(单次请求,10 条原始结果);②按元数据重新打分排序、淘汰
// 身份对不上的;③取分数最高的几条**并发**拉歌词;④丢弃 lrclist 为空的、丢弃解析后
// 非同步的(isTimedLRC);⑤按候选原本的分数名次(不是"谁先拉完")挑第一份真同步的
// 采纳——"有歌词"不等于"是对的那首"(见文件头注),分数更高的候选应该优先采纳,不能
// 让网络响应的先后顺序偷偷决定结果。
func resolveKuwoLyric(ctx context.Context, artist, title, album string, durationSecs float64) kuwoResult {
	items, err := kuwoSearch(ctx, artist, title)
	if err != nil {
		// 没问成不是「查无此歌」:这一轮的结论不进查无缓存(见 lyricsubfetch.go)。
		noteLyricSubFetchFailure(ctx)
		return kuwoResult{}
	}
	if len(items) == 0 {
		return kuwoResult{}
	}
	candidates := kuwoRankItems(items, artist, title, album, durationSecs)
	if len(candidates) == 0 {
		return kuwoResult{}
	}

	type fetched struct {
		lrc  string
		it   kuwoSearchItem
		mark kuwoMachineMark
	}
	fetchedByRank := make([]*fetched, len(candidates))
	failedByRank := make([]bool, len(candidates))
	var wg sync.WaitGroup
	for i, c := range candidates {
		wg.Add(1)
		go func(rank int, item kuwoSearchItem) {
			defer wg.Done()
			musicID := kuwoMusicID(item.MusicRID)
			if musicID == "" {
				return
			}
			lines, mark, err := kuwoFetchLyric(ctx, musicID)
			if err != nil {
				failedByRank[rank] = true
				return
			}
			if len(lines) == 0 {
				return // lrclist 为空(纯音乐/伴奏/无歌词)——丢弃,见文件头注
			}
			lrc := kuwoBuildLRC(lines)
			if !isTimedLRC(lrc) {
				return // 解析后不是真同步的——丢弃,见文件头注
			}
			fetchedByRank[rank] = &fetched{lrc: lrc, it: item, mark: mark}
		}(i, c)
	}
	wg.Wait()

	// 按分数名次(rank 从 0 开始,分数已从高到低排过)挑第一个真的拿到同步歌词的,
	// 不是"谁先拉完网络请求"——并发只是为了不串行等 5 次网络往返,采纳顺序仍然由
	// 打分结果决定。
	lrcs := make([]string, len(fetchedByRank))
	for i, f := range fetchedByRank {
		if f != nil {
			lrcs[i] = f.lrc
		}
	}
	rank := kuwoPickFetchedRank(lrcs, durationSecs)
	if rank < 0 {
		// 一份词都没取到:有没问成的那几名就说不上是「有曲无词」,不进查无缓存。
		if slices.Contains(failedByRank, true) {
			noteLyricSubFetchFailure(ctx)
		}
		return kuwoResult{}
	}
	// 没问成的那几名里可能有更合适的那份:这一份不进缓存,下次再问(见 lyricsubfetch.go)。
	if kuwoFailedRankMayBeat(failedByRank, lrcs, rank, durationSecs) {
		noteLyricSubFetchFailure(ctx)
	}
	f := fetchedByRank[rank]
	// 机器生成标记先认逐字原文(带 `[by:]`),认不出再看退到 mlyric 时那份 LRC。
	yrc, mark := kuwoFetchLrcxYRC(ctx, kuwoMusicID(f.it.MusicRID))
	if !mark.machine {
		mark = f.mark
	}
	return kuwoResult{
		lyrics: mark.stamp(f.lrc), title: kuwoSongTitle(f.it.SongName), artist: f.it.Artist, album: f.it.Album,
		durationSecs: kuwoDurationSecs(f.it.Duration), cover: kuwoCoverURL(f.it.WebAlbumPicShort),
		yrc: yrc, machineGenerated: mark.machine,
	}
}

// kuwoFailedRankMayBeat:采纳第 rank 名时,取词没问成的那几名里有没有可能本该采纳的 —— 名次更靠前的;或者采纳的这份末句
// 对不上曲长(kuwoPickFetchedRank 退回了名次最前的),排在它后面的也可能是对得上的那份。曲长未知时只看名次。纯函数。
func kuwoFailedRankMayBeat(failed []bool, lrcs []string, rank int, durationSecs float64) bool {
	fits := durationSecs <= 0
	if !fits {
		last, ok := lastLRCTimestampSecs(lrcs[rank])
		fits = ok && durationFits(last, durationSecs)
	}
	for r, f := range failed {
		if f && (r < rank || !fits) {
			return true
		}
	}
	return false
}

// kuwoPickFetchedRank:取到词的那几名(lrcs 按名次排,没取到的是空串)里采纳哪一名。时间轴末句跟曲长对得上的
// (durationFits,跟打分同一把尺子)里名次最前的;一份都对不上、或曲长未知时取名次最前的那份。都没取到返回 -1。
// 酷我同一首常有几条同分的条目,配的词不一样完整,名次最前的那份可能是截断的。见 09 章决策 287。纯函数。
func kuwoPickFetchedRank(lrcs []string, durationSecs float64) int {
	first := -1
	for rank, lrc := range lrcs {
		if lrc == "" {
			continue
		}
		if first < 0 {
			first = rank
		}
		if last, ok := lastLRCTimestampSecs(lrc); ok && durationFits(last, durationSecs) {
			return rank
		}
	}
	return first
}
