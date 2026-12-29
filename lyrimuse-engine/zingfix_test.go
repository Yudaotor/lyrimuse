package main

import (
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

// Zing 审查的几条:占位歌手读 artists[]、中日韩歌不交罗马字、被拒与接口变形报失败原因、查无缓存 30 分钟、歌手为空不问、
// 时长闸加 12%、越南曲库的版本写法、检索词和取词逐条来、老格式 LRC 开头的署名行。testdata/zing 下是真实应答精简后的样子
// (歌词正文换成了占位句,时间戳原样)。见 09 章决策 483。

func zingTestdata(t *testing.T, name string) string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join("testdata", "zing", name))
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// zingTestdataItems:一份真实搜索应答里的 items。
func zingTestdataItems(t *testing.T, name string) []zingSearchItem {
	t.Helper()
	var out struct {
		Data struct {
			Items []zingSearchItem `json:"items"`
		} `json:"data"`
	}
	if err := json.Unmarshal([]byte(zingTestdata(t, name)), &out); err != nil {
		t.Fatal(err)
	}
	return out.Data.Items
}

const (
	zingTestSearchURL = "https://zingmp3.vn" + zingSearchPath
	zingTestLyricURL  = "https://zingmp3.vn" + zingLyricPath
	// GENE ON 的本地标签。
	zingGeneArtist = "The New Gene"
	zingGeneTitle  = "GENE ON (feat. Ly Ly, Hứa Kim Tuyền, Kai Đinh, 24k.Right & DuongK)"
	zingGeneAlbum  = "GENE ON (feat. Ly Ly, Hứa Kim Tuyền, Kai Đinh, 24k.Right & DuongK) - Single"
)

// zingCountingFake:签名、会话都不查的假服务器,数每个目标收到几次请求。
type zingCountingFake struct {
	mu   sync.Mutex
	hits map[string]int
	ids  []string
}

func (f *zingCountingFake) count(target string) int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.hits[target]
}

func (f *zingCountingFake) total() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	n := 0
	for _, v := range f.hits {
		n += v
	}
	return n
}

func withZingCountingFake(t *testing.T, handle func(r *http.Request, target string) (int, string)) *zingCountingFake {
	t.Helper()
	f := &zingCountingFake{hits: map[string]int{}}
	zingSimpleFake(t, func(r *http.Request, target string) (int, string) {
		f.mu.Lock()
		f.hits[target]++
		if target == zingTestLyricURL {
			f.ids = append(f.ids, r.URL.Query().Get("id"))
		}
		f.mu.Unlock()
		return handle(r, target)
	})
	return f
}

// 《GENE ON》:artistsNames 是占位名「Nhiều nghệ sĩ」,真名在 artists[] 里。改读 artists[] 之后歌手闸过、交出去的署名是真名;
// artists 为空时退回 artistsNames。
func TestZingPlaceholderArtistUsesArtistsArray(t *testing.T) {
	items := zingTestdataItems(t, "search-gene-on.json")
	gene := items[0]
	if gene.ArtistsNames != "Nhiều nghệ sĩ" {
		t.Fatalf("用例前提:第一条署名是占位名,实际 %q", gene.ArtistsNames)
	}
	if got := gene.artistName(); got != "The New Gene, Lyly, Hứa Kim Tuyền, Kai Đinh, 24k.Right" {
		t.Errorf("占位名换成 artists[] 拼起来的真名,实际 %q", got)
	}
	if s := zingCandidateScore(gene, zingGeneArtist, zingGeneTitle, zingGeneAlbum, 204); s < 0 {
		t.Errorf("真名对得上本地歌手,应过闸:%d", s)
	}
	placeholderOnly := gene
	placeholderOnly.Artists = nil
	if got := placeholderOnly.artistName(); got != "Nhiều nghệ sĩ" {
		t.Errorf("artists 为空时退回 artistsNames,实际 %q", got)
	}
	if s := zingCandidateScore(placeholderOnly, zingGeneArtist, zingGeneTitle, zingGeneAlbum, 204); s >= 0 {
		t.Errorf("只有占位名时歌手闸不过、单曲三角也挡着(用例前提):%d", s)
	}
	if got := items[1].artistName(); got != items[1].ArtistsNames {
		t.Errorf("不是占位名的照用 artistsNames:%q", got)
	}

	search := zingTestdata(t, "search-gene-on.json")
	withZingCountingFake(t, func(_ *http.Request, target string) (int, string) {
		switch target {
		case zingTestSearchURL:
			return http.StatusOK, search
		case zingTestLyricURL:
			return http.StatusOK, zingTestLyric("")
		}
		return http.StatusNotFound, ""
	})
	r := zingLyric(qqRoundCtx(), zingGeneArtist, zingGeneTitle, zingGeneAlbum, 204)
	if r.lyrics == "" || r.yrc == "" || r.artist != "The New Gene, Lyly, Hứa Kim Tuyền, Kai Đinh, 24k.Right" || r.title != "GENE ON" {
		t.Errorf("应交出逐字、署名是真名:%+v", r)
	}
}

// 学到的别名不学占位署名:同一本地歌手名下采纳的候选都署「Nhiều nghệ sĩ」时学不到别名;占位署名也不进「唯一」判断,
// 别的条目的真别名照学。
func TestLearnedSourceArtistAliasSkipsPlaceholderCredit(t *testing.T) {
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		"Anh Trai A, B & C|XINH|CÔNG DIỄN 5":         learnedEntry("zing", "Nhiều nghệ sĩ"),
		"Anh Trai A, B & C|NHƯ NGÀY ĐẦU|CÔNG DIỄN 5": learnedEntry("zing", "Nhiều nghệ sĩ"),
	}))
	if got := learnedSourceArtistAlias("Anh Trai A, B & C", ""); got != "" {
		t.Errorf("占位署名不该学成别名,却学到了 %q", got)
	}
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		"王子|The Guilty Ones|": learnedEntry("kugou", "Prince"),
		"王子|Why|":             learnedEntry("zing", "Various Artists"),
		"王子|Other|":           learnedEntry("qq", "群星"),
	}))
	if got := learnedSourceArtistAlias("王子", ""); got != "Prince" {
		t.Errorf("占位署名不进唯一判断,真别名照学,实际 %q", got)
	}
	for _, name := range []string{"Nhiều nghệ sĩ", "NHIỀU NGHỆ SĨ", "Nhieu nghe si", "various artists", "群星"} {
		if !isPlaceholderArtistCredit(name) {
			t.Errorf("%q 是占位署名", name)
		}
	}
	for _, name := range []string{"", "The New Gene", "Nhiều nghệ sĩ Việt", "群星闪耀"} {
		if isPlaceholderArtistCredit(name) {
			t.Errorf("%q 不是占位署名", name)
		}
	}
}

// 中日韩歌:Zing 给的是拼音 / 罗马音 / 韩文罗马字时不交,按名次看下一条;这一轮照样算问全了、进查无缓存。
// 歌词里有中日韩字的照交;本地没有中日韩字时拉丁字母的歌词照交(别的用例都是这种)。
func TestZingSkipsRomanizedLyricsForCJKSong(t *testing.T) {
	search := zingTestdata(t, "search-tian-yuan.json")
	lyric := zingTestdata(t, "lyric-pinyin.json")
	lrc := zingTestdata(t, "lyric-pinyin.lrc")
	const fileURL = "https://static-zmp3.zmdcdn.me/lyrics/test/pinyin.lrc"
	run := func(file string) (*zingCountingFake, zingResult) {
		f := withZingCountingFake(t, func(_ *http.Request, target string) (int, string) {
			switch target {
			case zingTestSearchURL:
				return http.StatusOK, search
			case zingTestLyricURL:
				return http.StatusOK, lyric
			case fileURL:
				return http.StatusOK, file
			}
			return http.StatusNotFound, ""
		})
		return f, zingLyric(qqRoundCtx(), "田园", "先说爱的人为什么先离开", "先说爱的人（我们之间只差一个结果）", 220)
	}
	f, r := run(lrc)
	if r.lyrics != "" {
		t.Errorf("中文歌配了拼音,不该交:%q", r.lyrics)
	}
	if f.count(zingTestLyricURL) == 0 || zingNoneCache.len() != 1 {
		t.Errorf("取过词、答了,应进查无缓存:取词 %d 次、查无缓存 %d 条", f.count(zingTestLyricURL), zingNoneCache.len())
	}
	// 歌词里有中日韩字:照交。
	if _, r := run(strings.Replace(lrc, "Zhàn wèi", "占位", 1)); r.lyrics == "" {
		t.Error("歌词里有汉字时照交")
	}

	// 越南歌的标签带中文艺名(「Duy Khánh 周周」)、歌名带中文括号:越南文歌词照交,拼音照样不交。
	for _, c := range []struct{ artist, title string }{{"VSTRA, Duy Khánh 周周", "Ai Ngoài Anh"}, {"VSTRA", "Ai Ngoài Anh (我爱你)"}} {
		withZingCountingFake(t, func(_ *http.Request, target string) (int, string) {
			switch target {
			case zingTestSearchURL:
				return http.StatusOK, zingTestSearch
			case zingTestLyricURL:
				return http.StatusOK, zingTestLyric("")
			}
			return http.StatusNotFound, ""
		})
		if r := zingLyric(qqRoundCtx(), c.artist, c.title, "", 201); r.lyrics == "" || r.yrc == "" {
			t.Errorf("%s《%s》:越南文歌词照交:%+v", c.artist, c.title, r)
		}
	}
	for _, s := range []string{"Trời xanh", "Một hai", "ĐI", "Ừ", "Sẽ"} {
		if !hasVietnameseLetters(s) {
			t.Errorf("%q 有越南文字母", s)
		}
	}
	for _, s := range []string{"Rúguǒ bù ài yòu wèihé", "Hajimete no ruuburu wa", "Son deureora gwangbok", "Café à la crème"} {
		if hasVietnameseLetters(s) {
			t.Errorf("%q 没有越南文才有的字母", s)
		}
	}

	// 只有歌手或只有专辑带中日韩字也算;第一名是罗马字时看下一名,下一名有中日韩字就交它。
	const otherFile = "https://static-zmp3.zmdcdn.me/lyrics/test/cjk.lrc"
	for _, c := range []struct{ artist, album string }{{"田园", ""}, {"VSTRA", "中文专辑"}} {
		search := strings.ReplaceAll(zingTestSearch, `"artistsNames":"VSTRA, Tyronee"`, `"artistsNames":"`+c.artist+`"`)
		search = strings.ReplaceAll(search, `"artistsNames":"VSTRA"`, `"artistsNames":"`+c.artist+`"`)
		f := withZingCountingFake(t, func(r *http.Request, target string) (int, string) {
			switch {
			case target == zingTestSearchURL:
				return http.StatusOK, search
			case target == zingTestLyricURL && r.URL.Query().Get("id") == "ZOK1":
				return http.StatusOK, lyric
			case target == zingTestLyricURL:
				return http.StatusOK, zingTestLyric(otherFile)
			case target == fileURL:
				return http.StatusOK, lrc
			case target == otherFile:
				return http.StatusOK, "[00:21.84]占位句一\n[00:24.00]占位句二\n[00:26.00]占位句三\n"
			}
			return http.StatusNotFound, ""
		})
		r := zingLyric(qqRoundCtx(), c.artist, "Ai Ngoài Anh", c.album, 201)
		if !strings.Contains(r.lyrics, "占位句一") || r.album != "Album" || len(f.ids) != 2 {
			t.Errorf("歌手 %q 专辑 %q:第一名罗马字不交、交第二名带汉字的:%+v 取词 %v", c.artist, c.album, r, f.ids)
		}
	}
}

// 失败分类:401 / 403 / 451、200 的空应答体、不是 JSON、别的错误码报 zing_rejected,JSON 里没有 err、data 不是认识的形状报
// zing_endpoint_changed;都算没问成、不进查无缓存、不搜下一条。5xx、429 不报。真实的查无应答清掉原因、进查无缓存。
func TestZingSearchFailuresAreClassified(t *testing.T) {
	p := zingProvider{}
	for _, c := range []struct {
		name   string
		status int
		body   string
		reason string
	}{
		{"401", http.StatusUnauthorized, "", lyricFailureReasonZingRejected},
		{"403 网页", http.StatusForbidden, "<html>denied</html>", lyricFailureReasonZingRejected},
		{"451", http.StatusUnavailableForLegalReasons, "", lyricFailureReasonZingRejected},
		{"200 空应答体", http.StatusOK, " ", lyricFailureReasonZingRejected},
		{"200 网页", http.StatusOK, "<html><body>restricted</body></html>", lyricFailureReasonZingRejected},
		{"err -1", http.StatusOK, `{"err":-1,"msg":"x"}`, lyricFailureReasonZingRejected},
		{"err -403", http.StatusOK, `{"err":-403,"msg":"x"}`, lyricFailureReasonZingRejected},
		{"-201 没下发 cookie", http.StatusOK, zingTestdata(t, "session-201.json"), lyricFailureReasonZingRejected},
		{"没有 err", http.StatusOK, `{"msg":"Success","data":{"items":[]}}`, lyricFailureReasonZingEndpointChanged},
		{"data 换了形状", http.StatusOK, `{"err":0,"data":{"songs":[]}}`, lyricFailureReasonZingEndpointChanged},
		{"data 为 null", http.StatusOK, `{"err":0,"data":null}`, lyricFailureReasonZingEndpointChanged},
		{"没有 data", http.StatusOK, `{"err":0,"msg":"Success"}`, lyricFailureReasonZingEndpointChanged},
		{"items 换了类型", http.StatusOK, `{"err":0,"data":{"items":{"a":1}}}`, lyricFailureReasonZingEndpointChanged},
		{"502", http.StatusBadGateway, "", ""},
		{"429", http.StatusTooManyRequests, "", ""},
	} {
		f := withZingCountingFake(t, func(*http.Request, string) (int, string) { return c.status, c.body })
		ctx, sub := withLyricSubFetch(qqRoundCtx())
		resolveZingLyric(ctx, "VSTRA", "Ai Ngoài Anh", "", 200)
		if p.DiagnosedFailure() != c.reason || p.QueryIndependentFailure() != c.reason {
			t.Errorf("%s:原因应是 %q,实际 %q / %q", c.name, c.reason, p.DiagnosedFailure(), p.QueryIndependentFailure())
		}
		if sub.complete(ctx) || f.total() != 1 {
			t.Errorf("%s:算没问成、不搜下一条,complete=%v、%d 个请求", c.name, sub.complete(ctx), f.total())
		}
		zingLyric(qqRoundCtx(), "VSTRA", "Ai Ngoài Anh", "", 200)
		if zingNoneCache.len() != 0 {
			t.Errorf("%s:不进查无缓存", c.name)
		}
	}
	zingSetLastFailureReason(lyricFailureReasonZingRejected)
	withZingCountingFake(t, func(*http.Request, string) (int, string) { return http.StatusOK, zingTestdata(t, "search-none.json") })
	zingLyric(qqRoundCtx(), "VSTRA", "Ai Ngoài Anh", "", 200)
	if p.DiagnosedFailure() != "" || zingNoneCache.len() != 1 {
		t.Errorf("真实的查无(只有 correctKeyword)是正常答了:清掉原因、进查无缓存,实际 %q、%d 条", p.DiagnosedFailure(), zingNoneCache.len())
	}
}

// 每个进程第一次请求固定回 -201、下发会话 cookie,带上重发是正常流程,不报被拒、不记接口熔断;带上之后还是 -201 才算被拒。
func TestZingSessionRenewalIsNotRejection(t *testing.T) {
	var mu sync.Mutex
	stillBlocked := false
	session := zingTestdata(t, "session-201.json")
	withZingFake(t, func(w http.ResponseWriter, r *http.Request, target string) {
		mu.Lock()
		defer mu.Unlock()
		if c, err := r.Cookie(zingCookieName); err != nil || c.Value != "rq1" || stillBlocked {
			http.SetCookie(w, &http.Cookie{Name: zingCookieName, Value: "rq1", Path: "/"})
			_, _ = fmt.Fprint(w, session)
			return
		}
		_, _ = fmt.Fprint(w, zingTestdata(t, "search-none.json"))
	})
	for i := range endpointTripAfter + 1 {
		zingCookieMu.Lock()
		zingCookie = ""
		zingCookieMu.Unlock()
		if _, err := zingSearch(qqRoundCtx(), fmt.Sprint("q", i)); err != nil {
			t.Fatalf("第 %d 次:换上 cookie 重发应答成,实际 %v", i, err)
		}
	}
	if zingLastFailureReasonNow() != "" {
		t.Errorf("头一次的 -201 不算被拒,实际 %q", zingLastFailureReasonNow())
	}
	mu.Lock()
	stillBlocked = true
	mu.Unlock()
	if _, err := zingSearch(qqRoundCtx(), "x"); err == nil || zingLastFailureReasonNow() != lyricFailureReasonZingRejected {
		t.Errorf("带上新 cookie 还是 -201 算被拒:err=%v 原因 %q", err, zingLastFailureReasonNow())
	}

	// 每次都下发一个新 cookie、每次都回 -201:只重发一次,算被拒。
	n := 0
	withZingFake(t, func(w http.ResponseWriter, _ *http.Request, _ string) {
		mu.Lock()
		defer mu.Unlock()
		n++
		http.SetCookie(w, &http.Cookie{Name: zingCookieName, Value: fmt.Sprint("rq", n), Path: "/"})
		_, _ = fmt.Fprint(w, session)
	})
	if _, err := zingSearch(qqRoundCtx(), "y"); err == nil || n != 2 || zingLastFailureReasonNow() != lyricFailureReasonZingRejected {
		t.Errorf("换了 cookie 还是 -201:只重发一次、算被拒,err=%v 请求 %d 次 原因 %q", err, n, zingLastFailureReasonNow())
	}
}

// 同一个接口连着被拒 endpointTripAfter 次之后停发;中间正常答了一次(err 0)就从头数。
func TestZingRejectionsTripEndpointBreaker(t *testing.T) {
	rejecting := true
	f := withZingCountingFake(t, func(*http.Request, string) (int, string) {
		if rejecting {
			return http.StatusOK, `{"err":-1,"msg":"x"}`
		}
		return http.StatusOK, zingTestdata(t, "search-none.json")
	})
	for i := range endpointTripAfter - 1 {
		zingLyric(qqRoundCtx(), "VSTRA", fmt.Sprint("Before ", i), "", 200)
	}
	rejecting = false
	zingLyric(qqRoundCtx(), "VSTRA", "Accepted", "", 200)
	rejecting = true
	for i := range endpointTripAfter - 1 {
		zingLyric(qqRoundCtx(), "VSTRA", fmt.Sprint("After ", i), "", 200)
	}
	// 正常答的那一首是查无,两条检索词各搜一次。
	if sent, want := f.count(zingTestSearchURL), 2*(endpointTripAfter-1)+2; sent != want {
		t.Errorf("中间正常答了一次就从头数,一直没停发:该发 %d 次,实际 %d", want, sent)
	}
	for i := range 3 {
		zingLyric(qqRoundCtx(), "VSTRA", fmt.Sprint("Trip ", i), "", 200)
	}
	if sent, want := f.count(zingTestSearchURL), 2*(endpointTripAfter-1)+2+1; sent != want {
		t.Errorf("连着被拒 %d 次后该停发:该发 %d 次,实际 %d", endpointTripAfter, want, sent)
	}
}

// 取词:被拒、data 不是对象时报原因、算没问成,后面几名不再取;data 是空对象(没词)是答了没有,看下一名。
func TestZingLyricFetchFailuresStopFetching(t *testing.T) {
	p := zingProvider{}
	for _, c := range []struct {
		name         string
		status       int
		body         string
		wantComplete bool
		wantReason   string
		wantFetches  int
	}{
		{"没词", http.StatusOK, `{"err":0,"msg":"Success","data":{}}`, true, "", 2},
		{"没有 data", http.StatusOK, `{"err":0,"msg":"Success"}`, true, "", 2},
		{"403", http.StatusForbidden, "<html></html>", false, lyricFailureReasonZingRejected, 1},
		{"err -1", http.StatusOK, `{"err":-1}`, false, lyricFailureReasonZingRejected, 1},
		{"data 是数组", http.StatusOK, `{"err":0,"data":[]}`, false, lyricFailureReasonZingEndpointChanged, 1},
		{"sentences 换了类型", http.StatusOK, `{"err":0,"data":{"sentences":"x"}}`, false, lyricFailureReasonZingEndpointChanged, 1},
		{"502", http.StatusBadGateway, "", false, "", 2},
	} {
		f := withZingCountingFake(t, func(r *http.Request, target string) (int, string) {
			switch {
			case target == zingTestSearchURL:
				return http.StatusOK, zingTestSearch
			case target == zingTestLyricURL && r.URL.Query().Get("id") == "ZOK1":
				return c.status, c.body
			case target == zingTestLyricURL:
				return http.StatusOK, zingTestLyric("")
			}
			return http.StatusNotFound, ""
		})
		ctx, sub := withLyricSubFetch(qqRoundCtx())
		r := resolveZingLyric(ctx, "VSTRA", "Ai Ngoài Anh", "", 201)
		if sub.complete(ctx) != c.wantComplete || p.DiagnosedFailure() != c.wantReason || f.count(zingTestLyricURL) != c.wantFetches {
			t.Errorf("%s:complete=%v、原因 %q、取词 %d 次,期望 %v、%q、%d", c.name, sub.complete(ctx), p.DiagnosedFailure(),
				f.count(zingTestLyricURL), c.wantComplete, c.wantReason, c.wantFetches)
		}
		if c.wantFetches == 2 && r.album != "Album" {
			t.Errorf("%s:第一名没给词,退到第二名: %+v", c.name, r)
		}
	}
}

// 请求都问成了、没拿到词的结论缓存 30 分钟:时长抖动以内命中,换时长、不知道时长、过期重问;没问成的不进。
func TestZingNoneCache(t *testing.T) {
	now := withTTLCacheClock(t)
	status := http.StatusOK
	f := withZingCountingFake(t, func(*http.Request, string) (int, string) {
		return status, zingTestdata(t, "search-none.json")
	})
	searches := func() int { return f.count(zingTestSearchURL) }
	zingLyric(qqRoundCtx(), "VSTRA", "Ai Ngoài Anh", "", 200)
	if searches() != 2 {
		t.Fatalf("查无:两条检索词各一次,实际 %d", searches())
	}
	zingLyric(qqRoundCtx(), "VSTRA", "Ai Ngoài Anh", "", 201.5)
	if searches() != 2 {
		t.Errorf("时长抖动以内命中查无缓存,实际又发了 %d 次", searches()-2)
	}
	zingLyric(qqRoundCtx(), "VSTRA", "Ai Ngoài Anh", "", 210)
	if searches() != 4 {
		t.Errorf("时长差出抖动范围重问,实际 %d", searches())
	}
	zingLyric(qqRoundCtx(), "VSTRA", "Ai Ngoài Anh", "", 0)
	if searches() != 6 {
		t.Errorf("不知道时长的另算一键,实际 %d", searches())
	}
	*now = now.Add(zingNoneTTL + time.Second)
	zingLyric(qqRoundCtx(), "VSTRA", "Ai Ngoài Anh", "", 200)
	if searches() != 8 {
		t.Errorf("过了 30 分钟重问,实际 %d", searches())
	}
	status = http.StatusBadGateway
	zingLyric(qqRoundCtx(), "VSTRA", "Other", "", 200)
	if _, ok := zingNoneCache.get(zingCacheKey("VSTRA", "Other", "", 200)); ok || searches() != 9 {
		t.Errorf("没问成的不进查无缓存:%v、搜 %d 次", ok, searches())
	}
	if got := zingCacheKey("A", "B", "C", 201.4); got != "A|B|C|1" || zingCacheKey("A", "B", "C", 0) != "A|B|C|0" {
		t.Errorf("缓存键只分时长知不知道:%q", got)
	}
}

// 歌手为空(空白也算)一个请求都不发。
func TestZingEmptyArtistSendsNothing(t *testing.T) {
	f := withZingCountingFake(t, func(*http.Request, string) (int, string) { return http.StatusOK, zingTestSearch })
	for _, artist := range []string{"", "  "} {
		if r := zingLyric(qqRoundCtx(), artist, "Ai Ngoài Anh", "", 200); r.lyrics != "" {
			t.Errorf("歌手 %q:不该交词", artist)
		}
	}
	if f.total() != 0 {
		t.Errorf("歌手为空不发请求,实际 %d 个", f.total())
	}
}

// 时长闸:sourceDurationFits(12%)和 8 秒两道都要过。
func TestZingDurationGate(t *testing.T) {
	item := zingSearchItem{EncodeID: "Z1", Title: "Ai Ngoài Anh", ArtistsNames: "VSTRA", HasLyric: true}
	for _, c := range []struct {
		local, cand float64
		pass        bool
	}{
		{200, 207, true},
		{200, 209, false}, // 4.5%,但差 9 秒
		{40, 46, false},   // 差 6 秒,但 13%
		{40, 44.5, true},  // 10%
		{30, 36, false},   // 17%
		{200, 0, true},    // 候选不报时长
		{0, 200, true},    // 本地不知道时长
	} {
		item.Duration = c.cand
		if got := zingCandidateScore(item, "VSTRA", "Ai Ngoài Anh", "", c.local) >= 0; got != c.pass {
			t.Errorf("本地 %v、候选 %v:过闸=%v,期望 %v", c.local, c.cand, got, c.pass)
		}
	}
}

// 越南曲库的版本写法:本地是原版时 Drill / Lofi / Vinahouse / Không Lời 这类不选;本地也带同一个词的照选;只在括号段和
// 「 - 」之后认,歌名正文里的词不算。
func TestZingVersionWords(t *testing.T) {
	for _, c := range []struct {
		field string
		want  []string
	}{
		{"Cứ Đi Rồi Sẽ Đến (Binie Drill)", []string{"drill"}},
		{"Lạc Trôi (Lofi Version)", []string{"lofi"}},
		{"Lạc Trôi (Lo-fi)", []string{"lofi"}},
		{"Lạc Trôi (Speed Up)", []string{"speed up"}},
		{"Lạc Trôi (Sped Up Version)", []string{"speed up"}},
		{"Lạc Trôi (Không Lời)", []string{"instrumental"}},
		{"Lạc Trôi [Hòa Tấu]", []string{"instrumental"}},
		{"Lạc Trôi - Vinahouse", []string{"vinahouse"}},
		{"Lạc Trôi (Beat)", []string{"beat"}},
		{"Lạc Trôi (Mashup)", []string{"mashup"}},
		{"Lạc Trôi (Nightcore)", []string{"nightcore"}},
		{"Lạc Trôi (8D Audio)", []string{"8d"}},
		{"Cứ Đi Rồi Sẽ Đến (Remake 1)", []string{"remake"}},
		{"Beat It", nil},
		{"Beat It (Single Version)", nil},
		{"Drill Thủ Đô", nil},
		{"Lạc Trôi (Version Nam)", nil},
		{"Lạc Trôi (Beatbox)", nil},
	} {
		got := zingVersionTags(c.field)
		if len(got) != len(c.want) {
			t.Errorf("%q:认出 %v,期望 %v", c.field, got, c.want)
			continue
		}
		for _, w := range c.want {
			if !got[w] {
				t.Errorf("%q:认出 %v,期望 %v", c.field, got, c.want)
			}
		}
	}
	if !zingVersionMismatch("Lạc Trôi", "", "Lạc Trôi (Lofi)", "") || zingVersionMismatch("Lạc Trôi (Lofi)", "", "Lạc Trôi (Lofi Version)", "") {
		t.Error("两边对称比:本地原版对 Lofi 不符,两边都是 Lofi 相符")
	}

	// 真实搜索《Cứ Đi Rồi Sẽ Đến》:本地 185 秒时 Drill 版(185 秒、带词)不再反超原版(186 秒)。
	items := zingTestdataItems(t, "search-cu-di-roi-se-den.json")
	var drill, orig, nam zingSearchItem
	for _, it := range items {
		switch it.EncodeID {
		case "uVZxDyvtHXvC":
			drill = it
		case "2gAphF2ZXMyK":
			orig = it
		case "XaVHYhjNrxBb":
			nam = it
		}
	}
	if drill.Duration != 185 || !drill.HasLyric || orig.Duration != 186 {
		t.Fatalf("用例前提:Drill 版 185 秒带词、原版 186 秒:%+v %+v", drill, orig)
	}
	if zingCandidateScore(drill, "Long Họ Huỳnh", "Cứ Đi Rồi Sẽ Đến", "Cứ Đi Rồi Sẽ Đến - Single", 185) >= 0 {
		t.Error("本地原版时 Drill 版不选")
	}
	if zingCandidateScore(orig, "Long Họ Huỳnh", "Cứ Đi Rồi Sẽ Đến", "Cứ Đi Rồi Sẽ Đến - Single", 185) < 0 {
		t.Error("原版照选")
	}
	// 存量当选那首:本地「(Remake 1)」、专辑「(Remake) - Single」,Zing 的「(Version Nam)」专辑也带 Remake,照选。
	if zingCandidateScore(nam, "Long Họ Huỳnh", "Cứ Đi Rồi Sẽ Đến (Remake 1)", "Cứ Đi Rồi Sẽ Đến (Remake) - Single", 170.127) < 0 {
		t.Error("Remake 单曲的 Version Nam 照选")
	}
}

// 检索词逐条发:第一条有过闸的不发第二条;取词按名次逐条取,第一份带时间轴的就停;同分时歌名跟本地一样的在前。
func TestZingQueriesAndFetchesOneAtATime(t *testing.T) {
	f := withZingCountingFake(t, func(_ *http.Request, target string) (int, string) {
		switch target {
		case zingTestSearchURL:
			return http.StatusOK, zingTestSearch
		case zingTestLyricURL:
			return http.StatusOK, zingTestLyric("")
		}
		return http.StatusNotFound, ""
	})
	if r := zingLyric(qqRoundCtx(), "VSTRA", "Ai Ngoài Anh", "", 201); r.lyrics == "" {
		t.Fatal("该交词")
	}
	if f.count(zingTestSearchURL) != 1 || f.count(zingTestLyricURL) != 1 || f.ids[0] != "ZOK1" {
		t.Errorf("搜 1 次、只取第一名:搜 %d 次、取词 %v", f.count(zingTestSearchURL), f.ids)
	}
	// 交了词的进词缓存:时长抖动以内命中,差出抖动范围按新时长重问。
	zingLyric(qqRoundCtx(), "VSTRA", "Ai Ngoài Anh", "", 202.5)
	if f.count(zingTestSearchURL) != 1 {
		t.Errorf("时长抖动以内命中词缓存,实际搜了 %d 次", f.count(zingTestSearchURL))
	}
	zingLyric(qqRoundCtx(), "VSTRA", "Ai Ngoài Anh", "", 196)
	if f.count(zingTestSearchURL) != 2 {
		t.Errorf("时长差出抖动范围重问,实际搜了 %d 次", f.count(zingTestSearchURL))
	}

	// 两条同分(时长一样)时,歌名跟本地一样的那条先取。
	tie := `{"err":0,"data":{"items":[
 {"encodeId":"ZFEAT","title":"Ai Ngoài Anh (feat. Tyronee)","artistsNames":"VSTRA","duration":200,"hasLyric":true},
 {"encodeId":"ZEXACT","title":"Ai Ngoài Anh","artistsNames":"VSTRA","duration":200,"hasLyric":true}]}}`
	f = withZingCountingFake(t, func(_ *http.Request, target string) (int, string) {
		switch target {
		case zingTestSearchURL:
			return http.StatusOK, tie
		case zingTestLyricURL:
			return http.StatusOK, zingTestLyric("")
		}
		return http.StatusNotFound, ""
	})
	if s1, s2 := zingCandidateScore(zingSearchItem{EncodeID: "a", Title: "Ai Ngoài Anh (feat. Tyronee)", ArtistsNames: "VSTRA", Duration: 200, HasLyric: true},
		"VSTRA", "Ai Ngoài Anh", "", 200), zingCandidateScore(zingSearchItem{EncodeID: "b", Title: "Ai Ngoài Anh", ArtistsNames: "VSTRA", Duration: 200, HasLyric: true},
		"VSTRA", "Ai Ngoài Anh", "", 200); s1 != s2 || s1 < 0 {
		t.Fatalf("用例前提:两条同分且都过闸,%d / %d", s1, s2)
	}
	if r := zingLyric(qqRoundCtx(), "VSTRA", "Ai Ngoài Anh", "", 200); r.title != "Ai Ngoài Anh" || len(f.ids) != 1 || f.ids[0] != "ZEXACT" {
		t.Errorf("同分时歌名一样的先取:交了 %q、取词 %v", r.title, f.ids)
	}
}

// 老格式 LRC 文件开头的「Bài hát: …」「Ca sĩ: …」署名行去掉;正文里同样写法的一行不动。
func TestZingParseLRCDropsLeadingCreditLines(t *testing.T) {
	got := zingParseLRC(zingTestdata(t, "lrc-old-format.lrc"))
	if len(got) == 0 || got[0].text != "Placeholder line 1" || got[0].ms != 13740 {
		t.Fatalf("开头两行署名去掉、从正文第一句起:%+v", got)
	}
	mid := zingParseLRC("[00:01.00]Ca Sĩ: X\n[00:02.00]Sáng tác: Y\n[00:10.00]Câu một\n[00:20.00]Ca sĩ: hát câu này\n")
	if len(mid) != 2 || mid[0].text != "Câu một" || mid[1].text != "Ca sĩ: hát câu này" {
		t.Errorf("只去开头连着的署名行,正文里的留着:%+v", mid)
	}
	if got := zingParseLRC("[00:01.00]Bài hát là của em\n"); len(got) != 1 {
		t.Errorf("不带冒号的不是署名行:%+v", got)
	}
}
