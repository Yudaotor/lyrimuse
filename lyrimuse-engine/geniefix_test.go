package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
)

// Genie 审查的几条:中日歌不交拼音 / 罗马音、被拒与接口变形报失败原因、查无缓存 30 分钟、歌手为空不问、时长闸加 12%、检索词和
// 取词逐条来、第一条检索词没问成时照用第二条、开头的歌名行与别的歌的抬头、反引号当撇号、Genie 曲库的版本写法、取词没问成时退到
// 纯文本。testdata/genie 下是真实应答精简后的样子(歌词正文换成了占位句,时间戳原样)。见 09 章决策 485。

const (
	genieTestSearchURL = "https://app.genie.co.kr/search/category/songs.json"
	genieTestLyricURL  = "https://dn.genie.co.kr/app/purchase/get_msl.asp"
)

func genieTestdata(t *testing.T, name string) string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join("testdata", "genie", name))
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// withGenieCaches:进程内缓存、查无缓存和失败原因换成空的,测完换回。
func withGenieCaches(t *testing.T) {
	t.Helper()
	genieMu.Lock()
	saved, savedNone := genieCache, genieNoneCache
	genieCache, genieNoneCache = newLyricResultCache[genieResult](), newTTLCache[genieResult](genieNoneTTL, 1024)
	genieMu.Unlock()
	savedFailure := genieLastFailureNow()
	genieSetLastFailure("")
	t.Cleanup(func() {
		genieMu.Lock()
		genieCache, genieNoneCache = saved, savedNone
		genieMu.Unlock()
		genieSetLastFailure(savedFailure)
	})
}

// genieFake:缓存清空的假服务器,记下取词请求的 songid(按到达顺序)。
type genieFake struct {
	*kgFake
	mu  sync.Mutex
	ids []string
}

func (f *genieFake) fetched() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return slices.Clone(f.ids)
}

func withGenieFake(t *testing.T, handle func(r *http.Request, target string) (int, string)) *genieFake {
	t.Helper()
	withGenieCaches(t)
	f := &genieFake{}
	f.kgFake = withKugouFakeReq(t, func(r *http.Request, target string) (int, string) {
		if target == genieTestLyricURL {
			f.mu.Lock()
			f.ids = append(f.ids, r.URL.Query().Get("songid"))
			f.mu.Unlock()
		}
		return handle(r, target)
	})
	return f
}

// genieTestSyncBody:一份 n 行的同步歌词应答,每行是 line(i)。
func genieTestSyncBody(n int, line func(i int) string) string {
	parts := make([]string, n)
	for i := range n {
		parts[i] = fmt.Sprintf("%q:%q", fmt.Sprint(10000+i*4000), line(i))
	}
	return "GenieCallback({" + strings.Join(parts, ",") + "});"
}

// 五月天《突然好想你》:Genie 的同步歌词全是拼音(真实 56 行),原文只在纯文本里。本地标签带汉字时拼音那份不交、看下一名;
// 都没有能用的同步歌词时交第一名的纯文本,这一轮照样算问全了。
func TestGenieSkipsRomanizedLyricsForChineseSong(t *testing.T) {
	const artist, title, album = "五月天", "突然好想你", "後青春期的詩"
	chinese := genieTestSyncBody(12, func(i int) string { return fmt.Sprintf("占位第 %d 句", i) })
	run := func(lyric func(id string) string, artist, title, album string) (genieResult, bool, *genieFake) {
		f := withGenieFake(t, func(r *http.Request, target string) (int, string) {
			if target == genieTestSearchURL {
				return http.StatusOK, genieTestdata(t, "search-tuiran.json")
			}
			return http.StatusOK, lyric(r.URL.Query().Get("songid"))
		})
		ctx, sub := withLyricSubFetch(qqRoundCtx())
		r := resolveGenieLyric(ctx, artist, title, album, 266)
		return r, sub.complete(ctx), f
	}
	pinyinFirst := func(id string) string {
		if id == "86472040" {
			return genieTestdata(t, "lyric-tuiran-pinyin.txt")
		}
		return genieNoLyrics
	}
	if lrc := genieBuildLRC(mustGenieLines(t, genieTestdata(t, "lyric-tuiran-pinyin.txt")), title, artist); !isTimedLRC(lrc) || !lyricsLookRomanized(lrc) {
		t.Fatal("前提:拼音那份是带时间轴的、一个中日韩字都没有")
	}
	r, complete, f := run(pinyinFirst, artist, title, album)
	if isTimedLRC(r.lyrics) || !r.plainOnly || r.lyrics != "占位第一句\n占位第二句" || r.album != "後 青春期的詩" || !complete {
		t.Errorf("拼音那份不交,交第一名的纯文本、算问全了:%+v complete=%v", r, complete)
	}
	if got := f.fetched(); len(got) < 2 || got[0] != "86472040" {
		t.Errorf("第一名是拼音时接着取下一名:%v", got)
	}
	// 纯文本也是拼音(真实应答里这一条就是):纯文本同样不用,交下一名的纯文本。
	f = withGenieFake(t, func(r *http.Request, target string) (int, string) {
		if target == genieTestSearchURL {
			return http.StatusOK, strings.Replace(genieTestdata(t, "search-tuiran.json"), `"占位第一句\n占位第二句"`, `"Zhan wei di yi ju"`, 1)
		}
		return http.StatusOK, pinyinFirst(r.URL.Query().Get("songid"))
	})
	if r := resolveGenieLyric(qqRoundCtx(), artist, title, album, 266); !r.plainOnly || r.lyrics != "占位第一句\n占位第二句" || r.album != "《姊妹》電視原聲帶" {
		t.Errorf("拼音的纯文本也不用,交下一名的纯文本:%+v", r)
	}
	// 第二名是汉字的同步歌词:交它。
	r, _, _ = run(func(id string) string {
		if id == "87962158" {
			return chinese
		}
		return pinyinFirst(id)
	}, artist, title, album)
	if !strings.Contains(r.lyrics, "占位第 0 句") || r.album != "《姊妹》電視原聲帶" {
		t.Errorf("下一名有汉字就交它:%+v", r)
	}
	// 歌名是拉丁字母、只有歌手或只有专辑带汉字、假名也算。
	withGenieFake(t, func(r *http.Request, target string) (int, string) {
		if target == genieTestSearchURL {
			return http.StatusOK, `{"searchResult":{"result":{"songs":{"total":1,"items":[{"song_id":5,"song_name":{"original":"Won't Cry"},` +
				`"artist_name":{"original":"Jay Chou"},"album_name":{"original":"最偉大的作品"},"duration":{"time":300},"lyrics":"",` +
				`"service_available":{"lyrics_service_yn":"Y"}}]}}}}`
		}
		return http.StatusOK, genieTestdata(t, "lyric-tuiran-pinyin.txt")
	})
	for _, c := range []struct{ artist, album string }{{"周杰倫 (Jay Chou)", ""}, {"Jay Chou", "最偉大的作品"}, {"Jay Chou", "ジェイ"}} {
		if r := resolveGenieLyric(qqRoundCtx(), c.artist, "Won't Cry", c.album, 300); isTimedLRC(r.lyrics) {
			t.Errorf("歌手 %q 专辑 %q:拼音那份不交:%+v", c.artist, c.album, r)
		}
	}
	if r := resolveGenieLyric(qqRoundCtx(), "Jay Chou", "Won't Cry", "", 300); !isTimedLRC(r.lyrics) {
		t.Error("前提:标签全是拉丁字母时照交")
	}
	// 本地标签只有谚文(韩国歌唱英文):英文词照交。只有汉字、假名的本地标签才算中日歌。
	english := genieTestSyncBody(12, func(i int) string { return fmt.Sprintf("English line %d", i) })
	withGenieFake(t, func(r *http.Request, target string) (int, string) {
		if target == genieTestSearchURL {
			return http.StatusOK, genieTestSearch
		}
		return http.StatusOK, english
	})
	if r := resolveGenieLyric(qqRoundCtx(), "검정치마", "Antifreeze", "201", 242); !strings.Contains(r.lyrics, "English line 0") {
		t.Errorf("本地只有谚文:英文词照交:%+v", r)
	}
	// 真实的韩文歌(아이유《밤편지》):谚文的同步歌词照交。
	withGenieFake(t, func(r *http.Request, target string) (int, string) {
		if target == genieTestSearchURL {
			return http.StatusOK, genieTestdata(t, "search-bampyeonji.json")
		}
		return http.StatusOK, genieTestdata(t, "lyric-bampyeonji.txt")
	})
	if r := resolveGenieLyric(qqRoundCtx(), "IU", "밤편지", "밤편지", 253); !strings.HasPrefix(r.lyrics, "[00:00.00]자리 표시 0\n") {
		t.Errorf("韩文歌照交同步歌词:%q", r.lyrics)
	}
	for _, c := range []struct {
		s    string
		want bool
	}{{"Zui pa kong qi", true}, {"Hajimete no", true}, {"English only", true}, {"最怕空气", false}, {"そっけない", false},
		{"우린", false}, {"Trời xanh", false}} {
		if lyricsLookRomanized(c.s) != c.want {
			t.Errorf("lyricsLookRomanized(%q) 应为 %v", c.s, c.want)
		}
	}
}

func mustGenieLines(t *testing.T, body string) []genieLine {
	t.Helper()
	lines, found, err := genieParseSyncLyric(body)
	if err != nil || !found {
		t.Fatalf("解析失败:%v %v", found, err)
	}
	return lines
}

// 搜索回 401 / 403 / 451、200 空应答体、200 网页报 genie_rejected;200 解不开或不是认识的形状报 genie_endpoint_changed。都算没问成、
// 不搜下一条、不进查无缓存;5xx、429 不报原因,照样问下一条检索词。真实的查无清掉原因、进查无缓存。
func TestGenieSearchFailuresAreClassified(t *testing.T) {
	p := genieProvider{}
	for _, c := range []struct {
		name     string
		status   int
		body     string
		reason   string
		searches int
	}{
		{"401", http.StatusUnauthorized, "", lyricFailureReasonGenieRejected, 1},
		{"403 网页", http.StatusForbidden, "<html>denied</html>", lyricFailureReasonGenieRejected, 1},
		{"451", http.StatusUnavailableForLegalReasons, "", lyricFailureReasonGenieRejected, 1},
		{"200 空应答体", http.StatusOK, " \n", lyricFailureReasonGenieRejected, 1},
		{"200 网页", http.StatusOK, "\n<!DOCTYPE html><html><body>blocked</body></html>", lyricFailureReasonGenieRejected, 1},
		{"200 不是 JSON", http.StatusOK, "error", lyricFailureReasonGenieEndpointChanged, 1},
		{"result 里没有 songs", http.StatusOK, `{"searchResult":{"result":{}},"Result":{"RetCode":"0"}}`, lyricFailureReasonGenieEndpointChanged, 1},
		{"songs 里既没有 items 也没有 total", http.StatusOK, `{"searchResult":{"result":{"songs":{"size":0}}}}`, lyricFailureReasonGenieEndpointChanged, 1},
		{"items 换了类型", http.StatusOK, `{"searchResult":{"result":{"songs":{"items":{"a":1}}}}}`, lyricFailureReasonGenieEndpointChanged, 1},
		{"502", http.StatusBadGateway, "", "", 2},
		{"429:不再问下一条", http.StatusTooManyRequests, "", "", 1},
		{"500 网页", http.StatusInternalServerError, genieTestdata(t, "lyric-500-page.html"), "", 2},
	} {
		f := withGenieFake(t, func(*http.Request, string) (int, string) { return c.status, c.body })
		ctx, sub := withLyricSubFetch(qqRoundCtx())
		resolveGenieLyric(ctx, "검정치마", "Antifreeze", "201", 242)
		if p.DiagnosedFailure() != c.reason || p.QueryIndependentFailure() != c.reason {
			t.Errorf("%s:原因应是 %q,实际 %q / %q", c.name, c.reason, p.DiagnosedFailure(), p.QueryIndependentFailure())
		}
		if sub.complete(ctx) || f.count(genieTestSearchURL) != c.searches {
			t.Errorf("%s:算没问成、搜 %d 次,实际 complete=%v、%d 次", c.name, c.searches, sub.complete(ctx), f.count(genieTestSearchURL))
		}
		genieLyric(qqRoundCtx(), "검정치마", "Antifreeze", "201", 242)
		if genieNoneCache.len() != 0 {
			t.Errorf("%s:不进查无缓存", c.name)
		}
	}
	withGenieFake(t, func(*http.Request, string) (int, string) { return http.StatusOK, genieTestdata(t, "search-none.json") })
	genieSetLastFailure(lyricFailureReasonGenieRejected)
	genieLyric(qqRoundCtx(), "검정치마", "Antifreeze", "201", 242)
	if p.DiagnosedFailure() != "" || genieNoneCache.len() != 1 {
		t.Errorf("真实的查无(total 0、items 空)是正常答了:清掉原因、进查无缓存,实际 %q、%d 条", p.DiagnosedFailure(), genieNoneCache.len())
	}
}

// 取词:被拒、网页、空应答体、换了形状时报原因、算没问成,后面几名不再取,退到这一名的纯文本;500(不存在的曲目 ID)算没问成、
// 不报原因,接着取下一名;「NOT FOUND LYRICS」是答了没有。
func TestGenieLyricFetchFailures(t *testing.T) {
	p := genieProvider{}
	for _, c := range []struct {
		name         string
		status       int
		body         string
		wantComplete bool
		wantReason   string
		wantFetches  int
	}{
		{"没有同步歌词", http.StatusOK, genieNoLyrics, true, "", 2},
		{"403", http.StatusForbidden, "<html></html>", false, lyricFailureReasonGenieRejected, 1},
		{"200 空应答体", http.StatusOK, "", false, lyricFailureReasonGenieRejected, 1},
		{"200 网页", http.StatusOK, "<html><body>blocked</body></html>", false, lyricFailureReasonGenieRejected, 1},
		{"换了形状", http.StatusOK, `{"lyrics":[]}`, false, lyricFailureReasonGenieEndpointChanged, 1},
		{"JSONP 里不是对照表", http.StatusOK, `GenieCallback([1,2]);`, false, lyricFailureReasonGenieEndpointChanged, 1},
		{"500 网页", http.StatusInternalServerError, genieTestdata(t, "lyric-500-page.html"), false, "", 2},
	} {
		f := withGenieFake(t, func(_ *http.Request, target string) (int, string) {
			if target == genieTestSearchURL {
				return http.StatusOK, genieTestSearch
			}
			return c.status, c.body
		})
		ctx, sub := withLyricSubFetch(qqRoundCtx())
		r := resolveGenieLyric(ctx, "검정치마", "Antifreeze", "201", 242)
		if sub.complete(ctx) != c.wantComplete || p.DiagnosedFailure() != c.wantReason || len(f.fetched()) != c.wantFetches {
			t.Errorf("%s:complete=%v 原因 %q 取词 %d 次,应为 %v %q %d", c.name, sub.complete(ctx), p.DiagnosedFailure(), len(f.fetched()),
				c.wantComplete, c.wantReason, c.wantFetches)
		}
		if !r.plainOnly || r.lyrics != "우린 오래 전부터" || r.album != "201" {
			t.Errorf("%s:退到第一名的纯文本:%+v", c.name, r)
		}
	}
}

// 搜索连着被拒(空应答体、403)时接口熔断跳闸、之后不再发出去;中间正常答一次就从头数。
func TestGenieRejectionsTripEndpointBreaker(t *testing.T) {
	for _, reject := range []struct {
		status int
		body   string
	}{{http.StatusOK, ""}, {http.StatusForbidden, "<html></html>"}} {
		rejecting := true
		f := withGenieFake(t, func(*http.Request, string) (int, string) {
			if rejecting {
				return reject.status, reject.body
			}
			return http.StatusOK, genieTestdata(t, "search-none.json")
		})
		for i := range endpointTripAfter - 1 {
			genieLyric(qqRoundCtx(), "검정치마", fmt.Sprint("Before ", i), "", 200)
		}
		rejecting = false
		genieLyric(qqRoundCtx(), "검정치마", "Accepted", "", 200)
		rejecting = true
		for i := range endpointTripAfter - 1 {
			genieLyric(qqRoundCtx(), "검정치마", fmt.Sprint("After ", i), "", 200)
		}
		// 正常答的那一首是查无,两条检索词各搜一次。
		if sent, want := f.count(genieTestSearchURL), 2*(endpointTripAfter-1)+2; sent != want {
			t.Errorf("%d:中间正常答了一次就从头数,一直没停发:该发 %d 次,实际 %d", reject.status, want, sent)
		}
		for i := range 3 {
			genieLyric(qqRoundCtx(), "검정치마", fmt.Sprint("Trip ", i), "", 200)
		}
		if sent, want := f.count(genieTestSearchURL), 2*(endpointTripAfter-1)+2+1; sent != want {
			t.Errorf("%d:连着被拒 %d 次后该停发:该发 %d 次,实际 %d", reject.status, endpointTripAfter, want, sent)
		}
	}
}

// 请求都问成了、没拿到词的结论缓存 30 分钟;时长抖动以内命中,换时长、不知道时长、过期重问;没问成的不进。有词的那份缓存同样按时长核。
func TestGenieNoneCache(t *testing.T) {
	now := withTTLCacheClock(t)
	status := http.StatusOK
	f := withGenieFake(t, func(*http.Request, string) (int, string) {
		return status, genieTestdata(t, "search-none.json")
	})
	searches := func() int { return f.count(genieTestSearchURL) }
	genieLyric(qqRoundCtx(), "검정치마", "Antifreeze", "", 200)
	if searches() != 2 {
		t.Fatalf("查无:两条检索词各一次,实际 %d", searches())
	}
	genieLyric(qqRoundCtx(), "검정치마", "Antifreeze", "", 201.5)
	if searches() != 2 {
		t.Errorf("时长抖动以内命中查无缓存,实际又发了 %d 次", searches()-2)
	}
	genieLyric(qqRoundCtx(), "검정치마", "Antifreeze", "", 210)
	if searches() != 4 {
		t.Errorf("时长差出抖动范围重问,实际 %d", searches())
	}
	genieLyric(qqRoundCtx(), "검정치마", "Antifreeze", "", 0)
	if searches() != 6 {
		t.Errorf("不知道时长的另算一键,实际 %d", searches())
	}
	*now = now.Add(genieNoneTTL + time.Second)
	genieLyric(qqRoundCtx(), "검정치마", "Antifreeze", "", 200)
	if searches() != 8 {
		t.Errorf("过了 30 分钟重问,实际 %d", searches())
	}
	status = http.StatusBadGateway
	genieLyric(qqRoundCtx(), "검정치마", "Other", "", 200)
	if _, ok := genieNoneCache.get(genieCacheKey("검정치마", "Other", "", 200)); ok || searches() != 10 {
		t.Errorf("没问成的不进查无缓存:%v、搜 %d 次", ok, searches())
	}
	if got := genieCacheKey("A", "B", "C", 201.4); got != "A|B|C|1" || genieCacheKey("A", "B", "C", 0) != "A|B|C|0" {
		t.Errorf("缓存键只分时长知不知道:%q", got)
	}

	// 有词的缓存:抖动以内命中,差出抖动范围按新时长重问。
	f = withGenieFake(t, func(r *http.Request, target string) (int, string) {
		if target == genieTestSearchURL {
			return http.StatusOK, genieTestSearch
		}
		return http.StatusOK, genieTestSync
	})
	genieLyric(qqRoundCtx(), "검정치마", "Antifreeze", "201", 242)
	genieLyric(qqRoundCtx(), "검정치마", "Antifreeze", "201", 243.5)
	if f.count(genieTestSearchURL) != 1 {
		t.Errorf("有词的缓存:抖动以内命中,实际搜 %d 次", f.count(genieTestSearchURL))
	}
	genieLyric(qqRoundCtx(), "검정치마", "Antifreeze", "201", 236)
	if f.count(genieTestSearchURL) != 2 {
		t.Errorf("有词的缓存:时长差出抖动范围重问,实际搜 %d 次", f.count(genieTestSearchURL))
	}
}

// 歌手为空(空白也算)一个请求都不发。
func TestGenieEmptyArtistSendsNothing(t *testing.T) {
	f := withGenieFake(t, func(*http.Request, string) (int, string) { return http.StatusOK, genieTestSearch })
	for _, artist := range []string{"", "  "} {
		if r := genieLyric(qqRoundCtx(), artist, "Antifreeze", "201", 242); r.lyrics != "" {
			t.Errorf("歌手 %q:不该交词", artist)
		}
	}
	if f.count(genieTestSearchURL)+f.count(genieTestLyricURL) != 0 {
		t.Error("歌手为空不发请求")
	}
}

// 时长闸:sourceDurationFits(12%)和 8 秒两道都要过。
func TestGenieDurationGate(t *testing.T) {
	for _, c := range []struct {
		local, cand float64
		ok          bool
	}{
		{40, 46, false},   // 差 6 秒但超过 12%
		{50, 57, false},   // 差 7 秒、12.3%
		{200, 209, false}, // 4.3% 但超过 8 秒
		{200, 207, true},
		{200, 0, true}, // 不知道时长不判
	} {
		item := genieItem(1, "Antifreeze", "검정치마", "201", c.cand, "")
		if got := genieCandidateScore(item, "검정치마", "Antifreeze", "201", c.local) >= 0; got != c.ok {
			t.Errorf("本地 %.0f 对候选 %.0f:过闸应为 %v", c.local, c.cand, c.ok)
		}
	}
}

// Genie 曲库常见的版本写法,共用版本闸不认:伴奏(MR、멜로디MR)、专辑名里的「실황」、不带括号的 Live、Sped Up、
// Piano / Orchestra / Band / Drama Ver.。只在 Genie 这层两边对称比,本地也带同一个词的照收。
func TestGenieVersionWords(t *testing.T) {
	for _, c := range []struct {
		title, album string
		want         []string
	}{
		{"밤편지 (아이유 (IU)) (MR)", "", []string{"mr"}},
		{"밤편지 (아이유 (IU)) (멜로디MR)", "", []string{"mr"}},
		{"밤편지 (아이유) (MR 남자키 b1)", "", []string{"mr"}},
		{"Song (원키 MR)", "", []string{"mr"}},
		{"밤편지 - 아이유(IU) (MR)", "", []string{"mr"}},
		{"Song (feat. Mr. Big)", "", nil},
		{"Mr. Brightside", "", nil},
		{"오르막길", "작사가 윤종신 Live Part.1", []string{"live"}},
		{"처음 본 순간", "송골매 실황 음원", []string{"live"}},
		{"Song", "Unplugged Live", []string{"live"}},
		{"Song", "Concert Live 2", []string{"live"}},
		{"Live and Let Die", "", nil},
		{"Now And Forever (Live)", "Hell Freezes Over (Remastered) [Live]", nil},
		{"Song - Live", "", nil},
		{"Song (실황)", "", []string{"live"}},
		{"Song", "Live Through This", nil},
		{"Song", "Alive", nil},
		{"Song (Sped Up)", "", []string{"sped up"}},
		{"Song (Speed Up Ver.)", "", []string{"sped up"}},
		{"Lullaby (Orchestra Ver.)", "", []string{"orchestra ver"}},
		{"Song (Piano Ver.)", "", []string{"piano ver"}},
		{"Song (Band Version)", "", []string{"band ver"}},
		{"Song (Drama Ver.)", "", []string{"drama ver"}},
		{"Song (Japanese Ver.)", "", nil},
	} {
		got := genieVersionTags(c.title, c.album)
		var keys []string
		for k := range got {
			keys = append(keys, k)
		}
		slices.Sort(keys)
		if !slices.Equal(keys, c.want) {
			t.Errorf("%q / %q:版本词应为 %v,实际 %v", c.title, c.album, c.want, keys)
		}
	}
	for _, c := range []struct {
		name, candTitle, candAlbum, localTitle, localAlbum string
		ok                                                 bool
	}{
		{"伴奏", "밤편지 (MR)", "밤편지", "밤편지", "밤편지", false},
		{"不带括号的 Live 专辑", "오르막길", "작사가 윤종신 Live Part.1", "오르막길", "오르막길", false},
		{"专辑名带 실황", "처음 본 순간", "송골매 실황 음원", "처음 본 순간", "송골매 베스트", false},
		{"Sped Up", "Song (Sped Up)", "Single", "Song", "Single", false},
		{"Piano Ver.", "Song (Piano Ver.)", "Single", "Song", "Single", false},
		{"本地也是现场专辑", "오르막길", "작사가 윤종신 Live Part.1", "오르막길", "작사가 윤종신 Live Part.1", true},
		{"本地也是 Piano Ver.", "Song (Piano Ver.)", "Single", "Song (Piano Ver.)", "Single", true},
		{"都不带", "Song", "Single", "Song", "Single", true},
		{"括号里的 Live 归共用闸:本地「[Live]」对候选「(Live On MTV, 1994)」", "Hotel California (Live On MTV, 1994)", "Hell Freezes Over (Remaster 2018)",
			"Hotel California (Live On MTV, 1994)", "Hell Freezes Over (Remastered) [Live]", true},
		{"一边括号里、一边括号外的现场版", "怪物 (Live)", "The Easy Ride Live", "怪物 (Live)", "The Easy Ride 演唱会 (Live)", true},
	} {
		item := genieItem(1, c.candTitle, "가수", c.candAlbum, 200, "")
		if got := genieCandidateScore(item, "가수", c.localTitle, c.localAlbum, 200) >= 0; got != c.ok {
			t.Errorf("%s:过闸应为 %v", c.name, c.ok)
		}
	}
	// 本地括号里写 Live、候选是不带括号的现场专辑:Genie 这层两边都是 live(这一对共用版本闸自己认不出候选的 live,照旧由它判)。
	if genieVersionMismatch("오르막길 (Live)", "콘서트", "오르막길", "작사가 윤종신 Live Part.1") {
		t.Error("一边括号里、一边括号外的 live 在 Genie 这层算同一样")
	}
	// 真实搜索《밤편지》的 20 条(18 条是伴奏):歌手都换成原唱、都开着歌词服务,只看版本词和时长,也只有原版过闸。
	var out struct {
		SearchResult struct {
			Result struct {
				Songs struct {
					Items []genieSearchItem `json:"items"`
				} `json:"songs"`
			} `json:"result"`
		} `json:"searchResult"`
	}
	mustUnmarshalGenie(t, genieTestdata(t, "search-bampyeonji.json"), &out)
	var passed []int64
	for _, it := range out.SearchResult.Result.Songs.Items {
		it.Service.Lyrics, it.Artist.Original = "Y", "아이유 (IU)"
		if genieCandidateScore(it, "아이유 (IU)", "밤편지", "밤편지", 253) >= 0 {
			passed = append(passed, it.SongID)
		}
	}
	if !slices.Equal(passed, []int64{87034188, 87101810}) {
		t.Errorf("只有原版(单曲和专辑《Palette》两条)过闸,实际 %v", passed)
	}
}

// 检索词逐条发:第一条有过闸的就不发第二条,第一条没过闸时第二条在第一条答完之后才发;取词从第一名起逐条取,第一份带同步的就停。
// 第一条检索词没问成时照样问第二条、用它的结果,这一轮记没问成;第一条被拒时不再问。
func TestGenieQueriesAndFetchesOneAtATime(t *testing.T) {
	var mu sync.Mutex
	active, overlapped := 0, false
	firstEmpty := false
	f := withGenieFake(t, func(r *http.Request, target string) (int, string) {
		mu.Lock()
		active++
		if active > 1 {
			overlapped = true
		}
		mu.Unlock()
		defer func() { mu.Lock(); active--; mu.Unlock() }()
		time.Sleep(20 * time.Millisecond)
		switch {
		case target == genieTestSearchURL && firstEmpty && r.URL.Query().Get("query") == "Antifreeze 검정치마":
			return http.StatusOK, `{"searchResult":{"result":{"songs":{"total":0,"items":[]}}}}`
		case target == genieTestSearchURL:
			return http.StatusOK, genieTestSearch
		}
		return http.StatusOK, genieTestSync
	})
	if r := resolveGenieLyric(qqRoundCtx(), "검정치마", "Antifreeze", "201", 242); r.album != "201" || r.plainOnly {
		t.Fatalf("第一名带同步:%+v", r)
	}
	if f.count(genieTestSearchURL) != 1 || !slices.Equal(f.fetched(), []string{"11"}) {
		t.Errorf("第一条有过闸的不发第二条、第一名带同步就停:搜 %d 次,取词 %v", f.count(genieTestSearchURL), f.fetched())
	}
	firstEmpty = true
	if r := resolveGenieLyric(qqRoundCtx(), "검정치마", "Antifreeze", "201", 242); r.album != "201" {
		t.Errorf("第一条没过闸时用第二条:%+v", r)
	}
	if f.count(genieTestSearchURL) != 3 || overlapped {
		t.Errorf("第二条在第一条答完之后才发:共搜 %d 次,有没有同时在途 %v", f.count(genieTestSearchURL), overlapped)
	}

	// 第一条检索词 502:第二条的结果照用,这一轮不算问全、不进缓存。
	f = withGenieFake(t, func(r *http.Request, target string) (int, string) {
		switch {
		case target == genieTestSearchURL && r.URL.Query().Get("query") == "Antifreeze 검정치마":
			return http.StatusBadGateway, ""
		case target == genieTestSearchURL:
			return http.StatusOK, genieTestSearch
		}
		return http.StatusOK, genieTestSync
	})
	ctx, sub := withLyricSubFetch(qqRoundCtx())
	if r := resolveGenieLyric(ctx, "검정치마", "Antifreeze", "201", 242); r.album != "201" || sub.complete(ctx) {
		t.Errorf("第一条没问成照用第二条、不算问全:%+v complete=%v", r, sub.complete(ctx))
	}
	genieLyric(qqRoundCtx(), "검정치마", "Antifreeze", "201", 242)
	if genieCache.len() != 0 {
		t.Error("有一条检索词没问成的不进缓存")
	}

	// 第一条检索词被拒:第二条不发。
	f = withGenieFake(t, func(r *http.Request, target string) (int, string) {
		if target == genieTestSearchURL && r.URL.Query().Get("query") == "Antifreeze 검정치마" {
			return http.StatusForbidden, ""
		}
		return http.StatusOK, genieTestSearch
	})
	if r := resolveGenieLyric(qqRoundCtx(), "검정치마", "Antifreeze", "201", 242); r.lyrics != "" || f.count(genieTestSearchURL) != 1 {
		t.Errorf("被拒后不再问第二条:%+v,搜 %d 次", r, f.count(genieTestSearchURL))
	}
	ctx = qqRoundCtx()
	for _, c := range []struct {
		err  error
		next bool
	}{
		{genieStatusError(http.StatusBadGateway), true},
		{context.DeadlineExceeded, true},
		{genieStatusError(http.StatusTooManyRequests), false},
		{errHostRateLimited, false},
		{errGenieEndpointChanged, false},
		{errLyricSourceEmptyAnswer, false},
	} {
		if got := genieTryNextQuery(ctx, c.err); got != c.next {
			t.Errorf("%v 之后问不问下一条:应为 %v", c.err, c.next)
		}
	}
	cancelled, cancel := context.WithCancel(ctx)
	cancel()
	if genieTryNextQuery(cancelled, genieStatusError(http.StatusBadGateway)) {
		t.Error("这一轮已结束时不再问")
	}
}

// Diana Krall《Dancing In the Dark》:真实正文第一行是 0 毫秒的歌名,下一句 58.76 秒才开始,这一行当抬头去掉。只有歌名一行、
// 下一句紧跟着(唱出来的第一句)、或者不在 0 毫秒的,照留。
func TestGenieDropsLoneTitleLineAtZero(t *testing.T) {
	withGenieFake(t, func(r *http.Request, target string) (int, string) {
		if target == genieTestSearchURL {
			return http.StatusOK, genieTestdata(t, "search-dancing.json")
		}
		return http.StatusOK, genieTestdata(t, "lyric-dancing.txt")
	})
	r := resolveGenieLyric(qqRoundCtx(), "Diana Krall", "Dancing In the Dark", "The Look of Love", 348)
	if !strings.HasPrefix(r.lyrics, "[00:58.76]Placeholder line 1\n") || strings.Contains(r.lyrics, "Dancing In The Dark") {
		t.Errorf("0 毫秒的歌名行去掉:%q", r.lyrics[:min(len(r.lyrics), 80)])
	}
	line := func(ms int, text string) genieLine { return genieLine{ms, text} }
	for _, c := range []struct {
		name  string
		lines []genieLine
		want  int
	}{
		{"0 毫秒的歌名、下一句隔 58 秒", []genieLine{line(0, "Dancing In The Dark"), line(58760, "a")}, 1},
		{"正好隔 10 秒", []genieLine{line(0, "Dancing In The Dark"), line(10000, "a")}, 1},
		{"下一句 9.9 秒就开始:可能是唱出来的", []genieLine{line(0, "Dancing In The Dark"), line(9900, "a")}, 0},
		{"不在 0 毫秒", []genieLine{line(500, "Dancing In The Dark"), line(58760, "a")}, 0},
		{"不是歌名", []genieLine{line(0, "Something else"), line(58760, "a")}, 0},
		{"只有这一行", []genieLine{line(0, "Dancing In The Dark")}, 0},
		{"隔很久又唱一遍歌名:只去开头那一行", []genieLine{line(0, "Dancing In The Dark"), line(58760, "Dancing In The Dark")}, 1},
		{"歌名 + 歌手两行照旧都去", []genieLine{line(0, "Dancing In The Dark"), line(20000, "Diana Krall"), line(58760, "a")}, 2},
	} {
		if got := geniePrefixHeaderLines(c.lines, "Dancing In The Dark", "Diana Krall"); got != c.want {
			t.Errorf("%s:去掉 %d 行,应为 %d", c.name, got, c.want)
		}
	}
}

// MJ《Who Is It (7' Edit)》:Genie 这一条的正文其实是《Will You Be There》,第一行就写着「Will You Be There - Michael Jackson
// (마이클잭슨)」。抬头写着另一首歌的这份不交、纯文本也不用,看下一名。
func TestGenieSkipsLyricHeadedByAnotherSong(t *testing.T) {
	f := withGenieFake(t, func(r *http.Request, target string) (int, string) {
		if target == genieTestSearchURL {
			return http.StatusOK, genieTestdata(t, "search-whoisit.json")
		}
		if r.URL.Query().Get("songid") == "80808356" {
			return http.StatusOK, genieTestdata(t, "lyric-whoisit-other-song.txt")
		}
		return http.StatusOK, genieNoLyrics
	})
	r := resolveGenieLyric(qqRoundCtx(), "Michael Jackson", "Who Is It (7' Edit)", "The Essential Michael Jackson", 240)
	if !slices.Contains(f.fetched(), "80808356") {
		t.Fatalf("前提:取了 7' Edit 那条:%v", f.fetched())
	}
	if strings.Contains(r.lyrics, "Placeholder line") || r.album == "The Essential Michael Jackson" {
		t.Errorf("抬头是别的歌的那份不交、它的纯文本也不用:%+v", r)
	}

	l := func(texts ...string) []genieLine {
		out := make([]genieLine, len(texts))
		for i, s := range texts {
			out[i] = genieLine{i * 1000, s}
		}
		return out
	}
	for _, c := range []struct {
		name                      string
		lines                     []genieLine
		name0, artist, localTitle string
		want                      bool
	}{
		{"别的歌名 - 歌手", l("Will You Be There - Michael Jackson (마이클잭슨) ", "a"), "Who Is It (7' Edit)", "Michael Jackson", "Who Is It", true},
		{"歌手 - 别的歌名", l("검정치마 - Hollywood", "a"), "Antifreeze", "검정치마", "Antifreeze", true},
		{"第三行才是抬头", l("x", "y", "Hollywood - 검정치마"), "Antifreeze", "검정치마", "Antifreeze", true},
		{"「本名 (别名)」歌手的别名一侧", l("Through the Night - IU"), "밤편지", "아이유 (IU)", "밤편지", true},
		{"本条歌名 - 歌手", l("Antifreeze - 검정치마"), "Antifreeze", "검정치마", "Antifreeze", false},
		{"抬头写的是本地歌名", l("Who Is It - Michael Jackson"), "Who Is It (7' Edit)", "Michael Jackson", "Who Is It", false},
		{"抬头写的是本地歌名(Genie 的歌名是另一种写法)", l("Antifreeze - 검정치마"), "앤티프리즈", "검정치마", "Antifreeze", false},
		{"抬头是本地歌名去掉合作署名", l("Song A - 가수"), "다른 이름", "가수", "Song A feat. Someone Else", false},
		{"录入错别字", l("주 여호아는 - 성가대"), "주 여호와는", "성가대", "주 여호와는", false},
		{"正文里带「 - 」的句子", l("What - though love is old", "a"), "Dancing In The Dark", "Diana Krall", "Dancing In the Dark", false},
		{"第四行不看", l("a", "b", "c", "Hollywood - 검정치마"), "Antifreeze", "검정치마", "Antifreeze", false},
	} {
		if got := genieHeaderNamesOtherSong(c.lines, c.name0, c.artist, c.localTitle); got != c.want {
			t.Errorf("%s:应为 %v", c.name, c.want)
		}
	}
}

// George Benson《This Masquerade》:Genie 的正文拿反引号当撇号(「We`re lost」)。字母之间的换回撇号,同步歌词和纯文本都换;
// 别处的反引号不动。
func TestGenieFixesBacktickApostrophes(t *testing.T) {
	for in, want := range map[string]string{
		"We`re lost in a masquerade": "We're lost in a masquerade",
		"I`m, you`ll, don`t":         "I'm, you'll, don't",
		"a`b`c":                      "a'b'c",
		"singin` about":              "singin` about",
		"`quoted`":                   "`quoted`",
		"없`어":                        "없'어",
		"no backtick":                "no backtick",
	} {
		if got := genieFixApostrophes(in); got != want {
			t.Errorf("%q → %q,应为 %q", in, got, want)
		}
	}
	if got := genieBuildLRC([]genieLine{{1000, "We`re lost"}, {2000, "Won`t"}}, "This Masquerade", "George Benson"); got != "[00:01.00]We're lost\n[00:02.00]Won't\n" {
		t.Errorf("拼 LRC 时换:%q", got)
	}
	withGenieFake(t, func(r *http.Request, target string) (int, string) {
		if target == genieTestSearchURL {
			return http.StatusOK, strings.Replace(genieTestSearch, `"lyrics":"우린 오래 전부터"`, `"lyrics":"We`+"`"+`re lost"`, 1)
		}
		return http.StatusOK, genieNoLyrics
	})
	if r := resolveGenieLyric(qqRoundCtx(), "검정치마", "Antifreeze", "201", 242); r.lyrics != "We're lost" || !r.plainOnly {
		t.Errorf("纯文本也换:%+v", r)
	}
}

func mustUnmarshalGenie(t *testing.T, s string, out any) {
	t.Helper()
	if err := json.Unmarshal([]byte(s), out); err != nil {
		t.Fatal(err)
	}
}
