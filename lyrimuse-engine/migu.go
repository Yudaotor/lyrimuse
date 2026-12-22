package main

import (
	"context"
	"crypto/md5"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	neturl "net/url"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

// miguLyric 是歌词第九个候选来源(咪咕音乐,非官方接口:搜索→按元数据校验重排→并发拉
// 前几条歌词→挑第一份真同步的;选中的那条带 trcUrl 就再拉一份中文译文)。接口契约
// 用 curl 实测过两个端点:`pd.musicapp.migu.cn/MIGUM2.0/v1.0/content/search_all.do`
// 搜歌(带 `User-Agent` + `Referer: https://m.music.migu.cn/` 即可,不需要签名/登录),
// 结果里每条直接给 `lyricUrl`(逐行 LRC 文件)和可选的 `trcUrl`(同一时间轴的中文译文
// LRC,外语歌才有)——取词不用再多打一次接口,比酷我少一跳。
//
// 跟酷我(kuwo.go)最大的不同是**搜索排序基本可信**:同一批探测曲(周杰伦《稻香》、
// 梦然《少年》)原版录音室版本都排第一,Live/Remix 版在后。所以这里不像 kuwo 那样"完全
// 不信排序、按时长重新打分"——搜索结果里也没有时长字段可打——只套一遍跟别的源同一套
// 身份闸(lyricTitleAccepted / lyricSourceArtistMatches / versionTagsMismatch)淘汰不对
// 的,通过的保持咪咕原有顺序,取前几条并发拉词、按名次挑第一份真同步的。身份闸的必要性:
// 搜《稻香》第 4 条是 "周杰伦 - 稻香 / 稳重的牧牛铃"(用户上传的翻唱),歌手字段就不是
// 周杰伦,身份闸能直接挡掉。
//
// LRC 文件本身有两处咪咕特有的形状:① 前四行是挂着 00:01～00:04
// 真时间戳的元数据行——"歌曲名 稻香 / 歌手名 周杰伦 / 作词：… / 作曲：…",不剥掉的话
// 开头几秒会显示成歌词;前两行没有冒号,现有 creditLineRe / genericHanCreditLineRe
// 都认不出来,所以在 miguStripMetaLines 里专门剥(作词/作曲那两行跟别的源一样留给
// 下游既有的署名处理);② 译文 LRC 顶着同一套元数据头,同样要剥。
//
// 搜索结果没有时长字段,时长用恒定码率 MP3 的文件大小估(miguSearchItem.durationSecs),估出的时长跟本地对不上
// (sourceDurationFits)的不收,选中那条的时长交给打分层。`albums` 对不少曲目为空,
// 专辑参与身份闸时按空处理。逐字轨来自
// 搜索结果里的 `mrcurl`(加密的 MRC 文件),只给选中的那一条拉,解密与转换见 migumrc.go;LRC 只有纯文本、MRC 解得开的那条,
// 整行歌词从逐字压出来(见 resolveMiguLyric)。
//
// 合规提醒:这是网页/客户端接口、非公开 API 文档,"可能随时失效、要求验证码或发生变更"
// ——跟 kuwo.go 同一类风险,不是新引入一种风险类别。healthcheck 走
// enabledLyricSourceNames()(登记表里开着的联网源),接进去自动被覆盖。
type miguResult struct {
	lyrics, tr, title, artist, album string
	// yrc:MRC 解出的逐字轨(migumrc.go),没有 mrcurl 或解不开就是空串。
	yrc string
	// cover:搜索结果自带 imgItems(三档尺寸),不用再多发请求——见 miguCoverURL。拿不到
	// 就留空,交给 enrich.go 的 coverOrFallback 退到 Apple 封面。
	cover string
	// durationSecs:选中那条估出来的时长(秒),0 = 估不出来。见 miguSearchItem.durationSecs。
	durationSecs float64
	// plainOnly:选中的那条只有纯文本、没有时间戳,lyrics 装的就是纯文本(经 untimedLyricsText 整理)。语义同
	// deezerResult.plainOnly:分数恒 -1,只有用户在弹窗里手点才采用;这时不带译文和逐字轨。
	plainOnly bool
	// instrumental:选中的那条歌词文件是纯音乐占位(isInstrumentalPlaceholderLyric),lyrics 为空。
	instrumental bool
}

var (
	miguMu    sync.Mutex
	miguCache = newLyricResultCache[miguResult]()
	// miguNoneCache:请求都问成了、没拿到词的结论(查无此歌、都被闸拦下、有曲无词、纯音乐占位),键同 miguCache。同酷我的 kuwoNoneCache。
	miguNoneCache = newTTLCache[miguResult](miguNoneTTL, 1024)
)

// miguNoneTTL:没拿到词的结论留多久。代价是咪咕这段时间里补了词最多晚这么久看到。
const miguNoneTTL = 30 * time.Minute

// miguProvider 把 miguLyric 接到 LyricProvider 上。结果的源名由调度填(runLyricProvider)。
type miguProvider struct{ desc *ProviderDescriptor }

func (p miguProvider) Descriptor() *ProviderDescriptor { return p.desc }

// DiagnosedFailure:最近一次请求被拒(401 / 403 / 451,或搜索应答体的拒绝码,见 miguReportRejected)时交 migu_rejected,之后任何
// 一个接口正常答了就清掉。
func (p miguProvider) DiagnosedFailure() string { return miguLastFailureNow() }

func (p miguProvider) Resolve(ctx context.Context, q ProviderQuery, _ RoundEnv) SourceResult {
	r := miguLyric(ctx, q.Artist, q.SourceTitle, q.Album, q.DurationSecs)
	return SourceResult{lyr: r.lyrics, yrc: r.yrc, tr: r.tr, matchTitle: r.title, matchArtist: r.artist, matchAlbum: r.album, matchCover: r.cover,
		srcDur: r.durationSecs, plainOnly: r.plainOnly, instrumental: r.instrumental}
}

func miguLyric(ctx context.Context, artist, title, album string, durationSecs float64) miguResult {
	// 歌手空着不发请求:歌手闸在本地歌手为空时一律不过,搜了也挑不出来。
	if title == "" || strings.TrimSpace(artist) == "" {
		return miguResult{}
	}
	// 时长进键:时长闸、按别名认(miguAliasCandidate 要求时长已知)都看它,同一首歌换一个时长结果可能不同。
	key := artist + "|" + title + "|" + album + "|" + strconv.Itoa(int(durationSecs))
	miguMu.Lock()
	if v, ok := miguCache.get(key); ok {
		miguMu.Unlock()
		return v
	}
	miguMu.Unlock()
	if v, ok := miguNoneCache.get(key); ok {
		return v
	}

	ctx, sub := withLyricSubFetch(ctx)
	r := resolveMiguLyric(ctx, artist, title, album, durationSecs)
	// 有请求没问成的不缓存,见 lyricsubfetch.go。
	if !sub.complete(ctx) {
		return r
	}
	if r.lyrics != "" {
		miguMu.Lock()
		miguCache.put(key, r)
		miguMu.Unlock()
	} else {
		miguNoneCache.put(key, r)
	}
	return r
}

// miguSearchItem 只挑了搜索响应 songResultData.result[] 里用得上的字段(实测
// 响应结构核实过)。
type miguSearchItem struct {
	Name        string `json:"name"`
	CopyrightID string `json:"copyrightId"`
	LyricURL    string `json:"lyricUrl"` // 逐行 LRC 文件的直链;为空 = 这条没有歌词
	TrcURL      string `json:"trcUrl"`   // 中文译文 LRC 的直链;外语歌才有,多数为空
	MrcURL      string `json:"mrcurl"`   // 逐字歌词(加密 MRC)的直链;没有逐字时为空
	Singers     []struct {
		Name string `json:"name"`
	} `json:"singers"`
	Albums []struct {
		ID   string `json:"id"`
		Name string `json:"name"`
	} `json:"albums"` // 经常缺失
	ImgItems []miguImgItem `json:"imgItems"`
	// RateFormats / NewRateFormats:各档音质的文件信息,只用来估时长(durationSecs)。
	RateFormats    []miguRateFormat `json:"rateFormats"`
	NewRateFormats []miguRateFormat `json:"newRateFormats"`
	// SongAliasName / TranslateName:这首歌的别名(多个用「、」隔开,常是英文名或拼音)与译名,只给 miguAliasCandidate 用。
	SongAliasName string `json:"songAliasName"`
	TranslateName string `json:"translateName"`
	// duration:备用搜索(miguJadeiteSearch)那边直接给的时长(秒);search_all.do 的结果没有,为 0。
	duration float64
}

// aliasNames:SongAliasName 与 TranslateName 按「、」拆开后的各个写法。
func (it miguSearchItem) aliasNames() []string {
	var out []string
	for _, s := range []string{it.SongAliasName, it.TranslateName} {
		for _, a := range strings.Split(s, "、") {
			if a = strings.TrimSpace(a); a != "" {
				out = append(out, a)
			}
		}
	}
	return out
}

type miguRateFormat struct {
	Format   string `json:"format"`
	Size     string `json:"size"`
	FileType string `json:"fileType"`
}

// miguMP3Kbps:恒定码率 MP3 的格式码 → 码率(kbps)。PQ 020007 = 128k、HQ 020010 = 320k、LQ 000019 = 64k,按这个顺序取。
var miguMP3Kbps = []struct {
	format string
	kbps   float64
}{{"020007", 128}, {"020010", 320}, {"000019", 64}}

// miguTierAgreement:两档 MP3 估出的时长差这么多以内(占较长那个的比例)才算互相印证。
const miguTierAgreement = 0.02

// durationSecs 估这条录音的时长:恒定码率 MP3 的文件大小 × 8 ÷ 码率,跟实际时长差零点几秒。各档的文件不一定是同一份
// (同一条的三档能估出 63 / 81 / 201 秒),所以至少两档估出的时长差 miguTierAgreement 以内才认,取其中按 miguMP3Kbps
// 排在前面的那档;只有一档、或各档互相对不上,当不知道。这时用备用搜索给的 duration,都没有是 0。见 09 章决策 140、453。
func (it miguSearchItem) durationSecs() float64 {
	var est []float64
	for _, k := range miguMP3Kbps {
		if n := it.mp3Size(k.format); n > 0 {
			est = append(est, n*8/(k.kbps*1000))
		}
	}
	for i, a := range est {
		for _, b := range est[i+1:] {
			if durationsWithin(a, b, miguTierAgreement) {
				return a
			}
		}
	}
	return it.duration
}

// mp3Size:format 那一档 MP3 的文件大小(字节),先看 newRateFormats 再看 rateFormats,没有或不是正数为 0。
func (it miguSearchItem) mp3Size(format string) float64 {
	for _, list := range [][]miguRateFormat{it.NewRateFormats, it.RateFormats} {
		for _, f := range list {
			if f.Format != format || !strings.EqualFold(f.FileType, "mp3") {
				continue
			}
			if n, err := strconv.ParseFloat(f.Size, 64); err == nil && n > 0 {
				return n
			}
		}
	}
	return 0
}

type miguImgItem struct {
	Img         string `json:"img"`
	ImgSizeType string `json:"imgSizeType"` // "01"/"02"/"03",数字越大图越大
}

// artistName 把多个演唱者拼成一个字符串——身份闸 lyricSourceArtistMatches 自己会处理
// 分隔符与多歌手的情形,这里只负责给它一个跟别的源同形状的输入。
func (it miguSearchItem) artistName() string {
	names := make([]string, 0, len(it.Singers))
	for _, s := range it.Singers {
		if n := strings.TrimSpace(s.Name); n != "" {
			names = append(names, n)
		}
	}
	return strings.Join(names, "/")
}

func (it miguSearchItem) albumName() string {
	if len(it.Albums) == 0 {
		return ""
	}
	return strings.TrimSpace(it.Albums[0].Name)
}

func (it miguSearchItem) albumID() string {
	if len(it.Albums) == 0 {
		return ""
	}
	return strings.TrimSpace(it.Albums[0].ID)
}

// miguCoverURL 从 imgItems 里挑最大的一档("03"),没有就退到最后一条非空的。纯函数,
// 便于单测。
func miguCoverURL(it miguSearchItem) string {
	return miguPickImg(it.ImgItems)
}

func miguPickImg(items []miguImgItem) string {
	best := ""
	for _, img := range items {
		u := strings.TrimSpace(img.Img)
		if u == "" {
			continue
		}
		if img.ImgSizeType == "03" {
			return u
		}
		best = u
	}
	return best
}

// miguSearchQueries:咪咕的搜索词,按顺序试,前一个挑不出候选才用下一个。「歌手 歌名」一起搜时咪咕优先排这位
// 歌手的热门歌,歌名比较普通、又是新歌时,这首会被挤出前 20 条(Ariana Grande《oh well》:「Ariana Grande
// oh well」20 条全是她的旧歌,单搜「oh well」第二条就是它),所以再补一次只用歌名。补搜的结果照样过
// miguCandidateScore 的歌名 / 歌手 / 专辑闸。见 09 章决策 127。
func miguSearchQueries(artist, title string) []string {
	// 搜索词里歌名带编号时去掉带编号的那几层,见 lyricQueryTitle。
	title = strings.TrimSpace(lyricQueryTitle(title))
	combined := strings.TrimSpace(artist + " " + title)
	if combined == title || title == "" {
		return []string{combined}
	}
	return []string{combined, title}
}

// miguSearchQuery 按 miguSearchHosts 逐个主机问 search_all.do;都没问成(而且不是调用方取消)再问另一套搜索服务
// miguJadeiteSearch。
func miguSearchQuery(ctx context.Context, q string) ([]miguSearchItem, error) {
	var items []miguSearchItem
	err := tryEach(ctx, miguSearchHosts, func(host string) error {
		got, err := miguSearchAt(ctx, host, q)
		if err == nil {
			items = got
		}
		return err
	})
	if err != nil && ctx.Err() == nil {
		if got, jerr := miguJadeiteSearch(ctx, q); jerr == nil {
			return got, nil
		}
	}
	return items, err
}

// miguSearchAt 问一台主机的搜索端点。searchSwitch 只开 song 一类,pageSize=10——身份闸淘汰后剩下
// 的够挑;isCorrect=1 让咪咕自己纠一次错别字(实测不影响原版排第一)。
func miguSearchAt(ctx context.Context, host, q string) ([]miguSearchItem, error) {
	u := "https://" + host + "/MIGUM2.0/v1.0/content/search_all.do?text=" + neturl.QueryEscape(q) +
		"&pageNo=1&pageSize=10&searchSwitch=" + neturl.QueryEscape(`{"song":1}`) + "&isCorrect=1"
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Referer", "https://m.music.migu.cn/")
	req.Header.Set("User-Agent", "Mozilla/5.0")
	resp, err := doHTTPTracked(lyricHTTPClient(miguHTTPTimeout), req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if err := miguCheckStatus(req, resp); err != nil {
		return nil, err
	}
	var out struct {
		Code           string `json:"code"` // "000000" = 成功
		SongResultData struct {
			Result []miguSearchItem `json:"result"`
		} `json:"songResultData"`
	}
	if err := decodeJudgedLyricSourceJSON(req, resp, 2<<20, &out); err != nil {
		return nil, err
	}
	if out.Code != "" && out.Code != "000000" {
		// 查无结果时 code 仍是 000000(实测),别的值是服务端拒绝。
		miguReportRejected(req.URL)
		return nil, fmt.Errorf("code %s: %w", out.Code, errMiguRejected)
	}
	miguReportAccepted(req.URL)
	return out.SongResultData.Result, nil
}

// miguFetchLRC 拉一份 LRC 文件(lyricUrl / trcUrl 都是这个形状):纯文本,可能带 CRLF,
// 顶着咪咕的元数据头——统一在这里归一化换行并剥头,调用方拿到的就是能直接过
// isTimedLRC 的正文。个别文件是 GBK 编码,先转成 UTF-8(decodeLyricBytes);转不了就当这份文件不可用,
// 别把非法字节存进缓存。
func miguFetchLRC(ctx context.Context, url string) (string, error) {
	body, err := miguFetchFile(ctx, url, 512<<10)
	if err != nil {
		return "", err
	}
	text, ok := decodeLyricBytes(body)
	if !ok {
		return "", fmt.Errorf("lyric file is neither UTF-8 nor GB18030")
	}
	return miguStripMetaLines(text), nil
}

// miguFetchFile 下载一份歌词文件(lrc / trc / mrc)。https 没问成(连接被重置、超时、非 200)按 http 再取一次:
// d.musicapp.migu.cn 两种协议给的是同一个文件,别的主机没有这些文件。
func miguFetchFile(ctx context.Context, url string, maxBytes int64) ([]byte, error) {
	urls := []string{url}
	if rest, ok := strings.CutPrefix(url, "https://"); ok {
		urls = append(urls, "http://"+rest)
	}
	var body []byte
	err := tryEach(ctx, urls, func(u string) error {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
		if err != nil {
			return err
		}
		req.Header.Set("User-Agent", "Mozilla/5.0")
		resp, err := doHTTPTracked(lyricHTTPClient(miguHTTPTimeout), req)
		if err != nil {
			return err
		}
		defer resp.Body.Close()
		if err := miguCheckStatus(req, resp); err != nil {
			return err
		}
		b, err := io.ReadAll(io.LimitReader(resp.Body, maxBytes))
		if err != nil {
			return err
		}
		miguReportAccepted(req.URL)
		body = b
		return nil
	})
	return body, err
}

// miguMetaLineRe 认咪咕 LRC 顶部那两行没有冒号的元数据——"歌曲名 稻香"/"歌手名 周杰伦"
// (偶尔也见到带冒号的写法,一并收)。只认这两个词打头:它们不可能是真歌词的开头。
// 纯文本版本开头的 "@migu music@" 水印行同样剥掉,只认整行恰好是它。
// 作词/作曲那两行不在这里剥——别的源同样带这两行,交给下游既有的署名处理,不为一个源
// 另起一套口径。
var miguMetaLineRe = regexp.MustCompile(`^(歌曲名|歌手名)(\s|[:：]|$)|^@migu music@$`)

// metaLineTimestampRe 同 lrcTimestampRe,秒数允许一位:咪咕个别文件把开头那行写成 [00:1.00]。只用来认元数据行。
var metaLineTimestampRe = regexp.MustCompile(`\[\d{1,2}:\d{1,2}(?:[.:]\d{1,3})?\]`)

// miguStripMetaLines 把 CRLF 归一成 LF,剥掉元数据行和空行。只有时间戳的行留着:它标的是上一句在哪儿唱完
// (间奏从这里起),跟别的源一样交给下游。纯函数,便于单测。
func miguStripMetaLines(lrc string) string {
	lrc = strings.ReplaceAll(lrc, "\r\n", "\n")
	lrc = strings.ReplaceAll(lrc, "\r", "\n")
	var b strings.Builder
	for _, line := range strings.Split(lrc, "\n") {
		text := strings.TrimSpace(metaLineTimestampRe.ReplaceAllString(line, ""))
		if text == "" && !metaLineTimestampRe.MatchString(line) || miguMetaLineRe.MatchString(text) {
			continue
		}
		b.WriteString(strings.TrimRight(line, " \t"))
		b.WriteString("\n")
	}
	return b.String()
}

// miguCandidateScore 给一条搜索结果打分:通过身份闸 = 100,没通过 = -1(淘汰)。咪咕自己
// 的排序基本可信、结果里又没有时长字段,所以通过者一律同分,保留咪咕原有顺序
// ——这跟 kuwo.go 那套"不信排序、按时长重排"刻意不同,理由见文件头注。身份闸用跟别的源
// 完全一致的判定函数,不为这一个源另起一套更松的规则。估出的时长跟本地差超 12%(sourceDurationFits,
// 同酷我、酷狗、Deezer)的是另一次录音,不收;哪边不知道时长都不下结论。纯函数,便于单测。见 09 章决策 453。
func miguCandidateScore(item miguSearchItem, artist, title, album string, durationSecs float64) int {
	if strings.TrimSpace(item.LyricURL) == "" {
		return -1
	}
	if !lyricTitleAccepted(item.Name, title) {
		return -1
	}
	// 歌手写法对不上(「回春丹乐队」「七叔（叶泽浩）」)时,同名、专辑对得上、估出的时长差 1% 以内的照样认,同酷我等的兜底
	// (lyricRecordingTriangleMatchesGuarded),见 09 章决策 455。
	if !lyricSourceArtistMatches(item.artistName(), artist) &&
		!lyricRecordingTriangleMatchesGuarded(item.Name, item.albumName(), item.artistName(), item.durationSecs(), title, album, artist, durationSecs) {
		return -1
	}
	if versionTagsRejected(artist, title, album, durationSecs, item.artistName(), item.Name, item.albumName(), item.durationSecs()) {
		return -1
	}
	if !sourceDurationFits(durationSecs, item.durationSecs()) {
		return -1
	}
	return 100
}

// miguAliasDurationTolerance:按别名认的候选,估出的时长跟本地差多少以内才收。
const miguAliasDurationTolerance = 0.03

// miguAliasCandidate:歌名过不了闸、但别名或译名(aliasNames)有一个跟本地曲名归一相等的这一条能不能收 —— 本地是英文名
// 或拼音、咪咕登记的是中文原名(「Love Love Love」对「爱爱爱」)。别名有时挂的是别的歌(现场版的别名写着另一首的名字),
// 所以比 miguCandidateScore 严:本地时长已知、估出的时长差 miguAliasDurationTolerance 以内;歌手闸、版本闸照旧。见 09 章决策 155。
func miguAliasCandidate(item miguSearchItem, artist, title, album string, durationSecs float64) bool {
	if normLoose(title) == "" || strings.TrimSpace(item.LyricURL) == "" || !durationsWithin(item.durationSecs(), durationSecs, miguAliasDurationTolerance) {
		return false
	}
	if !lyricSourceArtistMatches(item.artistName(), artist) ||
		versionTagsRejected(artist, title, album, durationSecs, item.artistName(), item.Name, item.albumName(), item.durationSecs()) {
		return false
	}
	for _, a := range item.aliasNames() {
		if lyricTitleSameName(a, title) {
			return true
		}
	}
	return false
}

// miguMaxCandidatesToFetch 是通过身份闸后最多并发拉歌词的候选数。咪咕排序可信、原版
// 通常就是第一条,3 条足够覆盖"第一条恰好没词/不是同步歌词"的情况,不必像酷我拉 5 条。
const miguMaxCandidatesToFetch = 3

// resolveMiguLyric:①搜索(单次请求,10 条;挑不出候选时只用歌名再搜一次,两次都挑不出时才用按别名认的,见 miguAliasCandidate);
// ②身份闸、时长闸淘汰、保持原序;③取前几条**并发**拉
// LRC;④剥完头之后不是真同步的(isTimedLRC)先放一边;⑤按名次(不是"谁先拉完")挑第一份
// 同步的,LRC 只有纯文本、带 mrcurl 的那一名轮到它时拉 MRC,解得出带时间轴的逐字就从逐字压出整行歌词,算它同步(见 09 章决策 454);
// ⑥选中那条有 trcUrl 就再拉译文(同样剥头、同样要求同步;拉不到只是没有译文,不影响
// 正文);⑦一份同步的都没有时,按名次退回第一份纯文本(plainOnly,经 untimedLyricsText 整理,整理后不剩正文的不算)
// 或纯音乐占位(instrumental),口径同网易云、QQ 的纯文本。
func resolveMiguLyric(ctx context.Context, artist, title, album string, durationSecs float64) miguResult {
	var candidates, aliasCandidates []miguSearchItem
	for _, q := range miguSearchQueries(artist, title) {
		items, err := miguSearchQuery(ctx, q)
		if err != nil {
			// 请求没成(所有备用主机都失败)就别换搜索词再打一遍:换词救不了连不上。没问成不是「查无此歌」,这一轮的结论不进查无缓存。
			noteLyricSubFetchFailure(ctx)
			break
		}
		for _, it := range items {
			if miguCandidateScore(it, artist, title, album, durationSecs) >= 0 {
				candidates = append(candidates, it)
			} else if miguAliasCandidate(it, artist, title, album, durationSecs) {
				aliasCandidates = append(aliasCandidates, it)
			}
		}
		if len(candidates) > 0 {
			break
		}
	}
	if len(candidates) == 0 {
		candidates = aliasCandidates
	}
	if len(candidates) == 0 {
		return miguResult{}
	}
	if len(candidates) > miguMaxCandidatesToFetch {
		candidates = candidates[:miguMaxCandidatesToFetch]
	}

	type fetched struct {
		lrc, plain string
		// untimed:LRC 取到了、没有时间戳(不是纯音乐占位);plain 是整理后的正文,可能为空。
		untimed      bool
		instrumental bool
		failed       bool
	}
	fetchedByRank := make([]fetched, len(candidates))
	var wg sync.WaitGroup
	for i, it := range candidates {
		wg.Add(1)
		go func(rank int, item miguSearchItem) {
			defer wg.Done()
			lrc, err := miguFetchLRC(ctx, item.LyricURL)
			if err != nil {
				fetchedByRank[rank].failed = true
				return
			}
			switch {
			case isTimedLRC(lrc):
				fetchedByRank[rank].lrc = lrc
			case isInstrumentalPlaceholderLyric(lrc):
				fetchedByRank[rank].instrumental = true
			case strings.TrimSpace(lrc) != "":
				fetchedByRank[rank].untimed = true
				fetchedByRank[rank].plain = untimedLyricsText(lrc)
			}
		}(i, it)
	}
	wg.Wait()

	build := func(it miguSearchItem, lyrics string, plainOnly bool) miguResult {
		cover := miguCoverURL(it)
		if c := miguAlbumCover(ctx, it.albumID()); c != "" {
			cover = c
		}
		return miguResult{
			lyrics: lyrics, title: it.Name, artist: it.artistName(), album: it.albumName(),
			cover: cover, plainOnly: plainOnly, durationSecs: it.durationSecs(),
		}
	}
	// 名次更靠前的那条取词没问成、退到后面一条(或纯文本)时,这一份不进缓存,下次再问前面那条(见 lyricsubfetch.go)。
	for rank, f := range fetchedByRank {
		if f.failed {
			noteLyricSubFetchFailure(ctx)
		}
		it := candidates[rank]
		lrc, yrc := f.lrc, ""
		if lrc == "" && f.untimed {
			lrc, yrc = miguLyricsFromMRC(ctx, it.MrcURL)
		}
		if lrc == "" {
			continue
		}
		r := build(it, lrc, false)
		if u := strings.TrimSpace(it.TrcURL); u != "" {
			tr, err := miguFetchLRC(ctx, u)
			if err != nil {
				noteLyricSubFetchFailure(ctx)
			} else if isTimedLRC(tr) {
				r.tr = tr
			}
		}
		if yrc == "" {
			yrc = miguFetchMRCYRC(ctx, it.MrcURL)
		}
		r.yrc = yrc
		return r
	}
	for rank, f := range fetchedByRank {
		it := candidates[rank]
		if f.instrumental {
			return miguResult{title: it.Name, artist: it.artistName(), album: it.albumName(), durationSecs: it.durationSecs(), instrumental: true}
		}
		if f.plain != "" {
			return build(it, f.plain, true)
		}
	}
	return miguResult{}
}

// miguLyricsFromMRC:LRC 只有纯文本的那条,拉它的 MRC,解得出逐字就把逐字压成整行歌词(yrcToLineLRC),两份一起交;
// 没有 mrcurl、没取到、解不开或压出来不算带时间轴的歌词(isTimedLRC)时都是空串。
func miguLyricsFromMRC(ctx context.Context, url string) (lrc, yrc string) {
	yrc = miguFetchMRCYRC(ctx, url)
	if yrc == "" {
		return "", ""
	}
	lrc = yrcToLineLRC(yrc)
	if !isTimedLRC(lrc) {
		return "", ""
	}
	return lrc, yrc
}

// ---- 备用搜索:jadeite 的另一套搜索服务 ----
//
// 咪咕客户端现在用的搜索(jadeite.migu.cn/music_search/v3/search/searchAll),跟 search_all.do 不是同一个服务:
// search_all.do 的几个主机都没问成时才问它。请求要带客户端的签名头 —— md5(查询词 + miguJadeiteSignKey +
// miguJadeiteSignSalt + 设备号 + 毫秒时间戳),参数取自 lx-music 的咪咕源。结果的歌词地址跟 search_all.do 指向同一批
// 文件,但不给逐字(mrcurl 恒空),时长直接给(duration,秒)。实测见 09 章决策 140。

const (
	miguJadeiteURL      = "https://jadeite.migu.cn/music_search/v3/search/searchAll"
	miguJadeiteDeviceID = "963B7AA0D21511ED807EE5846EC87D20"
	miguJadeiteSignKey  = "6cdc72a439cef99a3418d2a78aa28c73"
	miguJadeiteSignSalt = "yyapp2d16148780a1dcc7408e06336b98cfd50"
	miguJadeiteSwitch   = `{"song":1,"album":0,"singer":0,"tagSong":1,"mvSong":0,"bestShow":1,"songlist":0,"lyricSong":0}`
	miguJadeiteUA       = "Mozilla/5.0 (Linux; U; Android 11.0.0; zh-cn; MI 11 Build/OPR1.170623.032) AppleWebKit/534.30 (KHTML, like Gecko) Version/4.0 Mobile Safari/534.30"
)

// miguJadeiteSign 算签名头:md5(查询词 + 密钥 + 盐 + 设备号 + 毫秒时间戳)的十六进制小写。
func miguJadeiteSign(q, ts string) string {
	sum := md5.Sum([]byte(q + miguJadeiteSignKey + miguJadeiteSignSalt + miguJadeiteDeviceID + ts))
	return hex.EncodeToString(sum[:])
}

type miguJadeiteItem struct {
	Name       string  `json:"name"`
	Album      string  `json:"album"`
	AlbumID    string  `json:"albumId"`
	Duration   float64 `json:"duration"`
	LrcURL     string  `json:"lrcUrl"`
	TrcURL     string  `json:"trcUrl"`
	MrcURL     string  `json:"mrcurl"`
	Img3       string  `json:"img3"`
	SingerList []struct {
		Name string `json:"name"`
	} `json:"singerList"`
}

// item 换成 search_all.do 那边的形状,后面的身份闸、取词照旧走同一套。
func (j miguJadeiteItem) item() miguSearchItem {
	it := miguSearchItem{Name: j.Name, LyricURL: j.LrcURL, TrcURL: j.TrcURL, MrcURL: j.MrcURL, duration: j.Duration}
	for _, s := range j.SingerList {
		it.Singers = append(it.Singers, struct {
			Name string `json:"name"`
		}{s.Name})
	}
	if j.Album != "" || j.AlbumID != "" {
		it.Albums = append(it.Albums, struct {
			ID   string `json:"id"`
			Name string `json:"name"`
		}{j.AlbumID, j.Album})
	}
	if strings.HasPrefix(j.Img3, "http") {
		it.ImgItems = []miguImgItem{{Img: j.Img3, ImgSizeType: "03"}}
	}
	return it
}

func miguJadeiteSearch(ctx context.Context, q string) ([]miguSearchItem, error) {
	ts := strconv.FormatInt(time.Now().UnixMilli(), 10)
	u := miguJadeiteURL + "?isCorrect=0&isCopyright=1&searchSwitch=" + neturl.QueryEscape(miguJadeiteSwitch) +
		"&pageSize=10&text=" + neturl.QueryEscape(q) + "&pageNo=1&sort=0&sid=USS"
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("uiVersion", "A_music_3.6.1")
	req.Header.Set("deviceId", miguJadeiteDeviceID)
	req.Header.Set("timestamp", ts)
	req.Header.Set("sign", miguJadeiteSign(q, ts))
	req.Header.Set("channel", "0146921")
	req.Header.Set("User-Agent", miguJadeiteUA)
	resp, err := doHTTPTracked(lyricHTTPClient(miguHTTPTimeout), req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if err := miguCheckStatus(req, resp); err != nil {
		return nil, err
	}
	var out struct {
		Code           string `json:"code"`
		SongResultData struct {
			ResultList [][]miguJadeiteItem `json:"resultList"`
		} `json:"songResultData"`
	}
	if err := decodeJudgedLyricSourceJSON(req, resp, 4<<20, &out); err != nil {
		return nil, err
	}
	if out.Code != "000000" {
		miguReportRejected(req.URL)
		return nil, fmt.Errorf("code %s: %w", out.Code, errMiguRejected)
	}
	miguReportAccepted(req.URL)
	var items []miguSearchItem
	for _, group := range out.SongResultData.ResultList {
		for _, j := range group {
			items = append(items, j.item())
		}
	}
	return items, nil
}

// ---- 专辑封面:按专辑 id 另问一次 ----
//
// 搜索结果里每首歌自带的 imgItems 是**这段录音最早所在那张专辑**的图,而 albums[0] 写的是这一条
// 实际所属的专辑 —— 精选集、合辑里两者对不上。实测「陶喆 - 飞机场的10:30」那条专辑写的是
// 「Ultrasound 乐之路 1997-2003」,图却是 1997 年首张专辑《David Tao》的蓝色封面;同一张精选集里
// 的「天天 (2003 Version)」「飞机场的10:30 (原始试听版)」配的又是精选集自己的封面。封面挂在专辑名
// 旁边展示、也会被当成这张专辑的封面存下来,所以按 albums[0].id 取专辑自己的那张。
//
// 只给**选中的那一条**问(一首歌一次),按专辑 id 缓存;问不到就退回歌曲自带的图,不比原来差。

const miguAlbumInfoPath = "/MIGUM2.0/v1.0/content/resourceinfo.do"

var (
	miguAlbumCoverMu    sync.Mutex
	miguAlbumCoverCache = map[string]string{} // 专辑 id → 封面地址(只存取到了的)
)

func miguAlbumCover(ctx context.Context, albumID string) string {
	if albumID == "" {
		return ""
	}
	miguAlbumCoverMu.Lock()
	if v, ok := miguAlbumCoverCache[albumID]; ok {
		miguAlbumCoverMu.Unlock()
		return v
	}
	miguAlbumCoverMu.Unlock()

	ctx, cancel := withCancelAfter(ctx, 4*time.Second)
	defer cancel()
	var body []byte
	_ = tryEach(ctx, miguAlbumHosts, func(host string) error {
		b, err := miguAlbumInfoAt(ctx, host, albumID)
		if err == nil {
			body = b
		}
		return err
	})
	if body == nil {
		return ""
	}
	cover := miguParseAlbumCover(body, albumID)
	if cover != "" {
		miguAlbumCoverMu.Lock()
		miguAlbumCoverCache[albumID] = cover
		miguAlbumCoverMu.Unlock()
	}
	return cover
}

// miguAlbumInfoAt 取一个主机上的专辑信息响应体;err 非 nil 是没问成。
func miguAlbumInfoAt(ctx context.Context, host, albumID string) ([]byte, error) {
	u := "https://" + host + miguAlbumInfoPath + "?needSimple=00&resourceType=2003&resourceId=" + neturl.QueryEscape(albumID)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Referer", "https://m.music.migu.cn/")
	req.Header.Set("User-Agent", "Mozilla/5.0")
	resp, err := doHTTPTracked(lyricHTTPClient(miguAlbumInfoTimeout), req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("status %d", resp.StatusCode)
	}
	return io.ReadAll(io.LimitReader(resp.Body, 1<<20))
}

// miguParseAlbumCover 从专辑信息响应里取封面。返回的资源必须是专辑(resourceType 2003)、而且就是要的那张。
func miguParseAlbumCover(body []byte, albumID string) string {
	var data struct {
		Code     string `json:"code"`
		Resource []struct {
			ResourceType string        `json:"resourceType"`
			AlbumID      string        `json:"albumId"`
			ImgItems     []miguImgItem `json:"imgItems"`
		} `json:"resource"`
	}
	if err := json.Unmarshal(body, &data); err != nil || data.Code != "000000" {
		return ""
	}
	for _, r := range data.Resource {
		if r.ResourceType != "2003" || (r.AlbumID != "" && r.AlbumID != albumID) {
			continue
		}
		if c := miguPickImg(r.ImgItems); c != "" {
			return c
		}
	}
	return ""
}
