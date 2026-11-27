package main

import (
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// VIBE 审查的几条:同步时间戳往回跳时交纯文本、被拒与接口变形报失败原因、查无缓存 30 分钟、歌手为空不问、时长闸加 12%、
// 按名次逐条取词、缓存键分时长知不知道。testdata/vibe 下是真实应答(正文换成了占位句,时间戳原样)。见 09 章决策 481。

func vibeTestdata(t *testing.T, name string) string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join("testdata", "vibe", name))
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// vibeTestdataLyric:一份真实取词应答里的 lyric。
func vibeTestdataLyric(t *testing.T, name string) vibeLyricBody {
	t.Helper()
	var out struct {
		Response struct {
			Result struct {
				Lyric vibeLyricBody `json:"lyric"`
			} `json:"result"`
		} `json:"response"`
	}
	if err := json.Unmarshal([]byte(vibeTestdata(t, name)), &out); err != nil {
		t.Fatal(err)
	}
	return out.Response.Result.Lyric
}

// withVibeCaches:进程内缓存、查无缓存和失败原因换成空的,测完换回。
func withVibeCaches(t *testing.T) {
	t.Helper()
	vibeMu.Lock()
	saved, savedNone := vibeCache, vibeNoneCache
	vibeCache, vibeNoneCache = newLyricResultCache[vibeResult](), newTTLCache[vibeResult](vibeNoneTTL, 1024)
	vibeMu.Unlock()
	savedFailure := vibeLastFailureNow()
	vibeSetLastFailure("")
	t.Cleanup(func() {
		vibeMu.Lock()
		vibeCache, vibeNoneCache = saved, savedNone
		vibeMu.Unlock()
		vibeSetLastFailure(savedFailure)
	})
}

func vibeIsSearchTarget(target string) bool { return strings.HasSuffix(target, "/v4/search/track") }

// Maxwell《The Urban Theme (Remastered 2021)》(28 个时间戳不停跳回 0 秒,拼 LRC 丢 15 句)和 Linkin Park《Foreword》(28 句挤进
// 13.9 秒、丢 20 句):同步那份不用,交 normalLyric 纯文本;这一轮照样算问全了、进缓存。
func TestVibeReversedTimelineFallsBackToPlain(t *testing.T) {
	for _, c := range []struct {
		search, lyric        string
		artist, title, album string
		dur                  float64
		dropped              int
	}{
		{"search-72972.json", "lyric-72972-reversed.json", "Maxwell", "The Urban Theme (Remastered 2021)", "Maxwell's Urban Hang Suite", 162.1, 15},
		{"search-228122.json", "lyric-228122-reversed.json", "LINKIN PARK", "Foreword", "Meteora (Deluxe Edition)", 13.4, 20},
	} {
		body := vibeTestdataLyric(t, c.lyric)
		orig, _ := vibeLyricTracks(body.SyncLyric.Contents)
		if lrc, dropped := vibeBuildLRC(body.SyncLyric.StartTimeIndex, orig); dropped != c.dropped || !isTimedLRC(lrc) {
			t.Fatalf("%s 前提:丢 %d 句、剩下的照样像带时间轴,实际丢 %d 句", c.lyric, c.dropped, dropped)
		}
		if _, ok := vibeSyncedLRC(1, body); ok {
			t.Errorf("%s:时间轴往回跳,同步那份不能用", c.lyric)
		}

		withVibeCaches(t)
		var fetched []string
		withKugouFakeReq(t, func(_ *http.Request, target string) (int, string) {
			if vibeIsSearchTarget(target) {
				return http.StatusOK, vibeTestdata(t, c.search)
			}
			fetched = append(fetched, target[strings.LastIndex(target, "/")+1:])
			return http.StatusOK, vibeTestdata(t, c.lyric)
		})
		r := vibeLyric(qqRoundCtx(), c.artist, c.title, c.album, c.dur)
		if !r.plainOnly || r.lyrics != strings.TrimSpace(body.NormalLyric.Text) || strings.Contains(r.lyrics, "[00:") {
			t.Errorf("%s:应交 normalLyric 纯文本: %+v", c.lyric, r)
		}
		if r.tr != "" {
			t.Errorf("%s:纯文本不带译文: %q", c.lyric, r.tr)
		}
		if vibeCache.len() != 1 {
			t.Errorf("%s:问全了,结果进缓存", c.lyric)
		}
		if len(fetched) == 0 || len(fetched) > vibeMaxCandidatesToFetch {
			t.Errorf("%s:取词 %v", c.lyric, fetched)
		}
	}
}

// 报告里那 12 份正常的同步歌词(时间戳原样)一句都不丢,照样交同步;只丢一句的照用。
func TestVibeNormalTimelinesKeepSync(t *testing.T) {
	var normal map[string]struct {
		StartTimeIndex []float64 `json:"startTimeIndex"`
		Lines          int       `json:"lines"`
	}
	if err := json.Unmarshal([]byte(vibeTestdata(t, "normal-start-times.json")), &normal); err != nil {
		t.Fatal(err)
	}
	if len(normal) != 12 {
		t.Fatalf("前提:12 份正常样本,实际 %d", len(normal))
	}
	syncBody := func(starts []float64, n int) vibeLyricBody {
		text := make([]string, n)
		for i := range text {
			text[i] = fmt.Sprintf("Line %d", i+1)
		}
		var b vibeLyricBody
		b.HasSyncLyric = true
		b.SyncLyric.StartTimeIndex = starts
		b.SyncLyric.Contents = []vibeLyricContent{{LanguageType: "default", Text: text}}
		return b
	}
	for name, s := range normal {
		if _, dropped := vibeBuildLRC(s.StartTimeIndex, make([]string, s.Lines)); dropped != 0 {
			t.Errorf("%s:正常样本丢了 %d 句", name, dropped)
		}
		if _, ok := vibeSyncedLRC(1, syncBody(s.StartTimeIndex, s.Lines)); !ok {
			t.Errorf("%s:正常样本该交同步", name)
		}
	}
	oneOff := []float64{10, 20, 19.5, 30, 40, 50}
	if lrc, ok := vibeSyncedLRC(1, syncBody(oneOff, len(oneOff))); !ok || strings.Count(lrc, "\n") != 5 {
		t.Errorf("只有一句时间写反:丢掉那一句,其余照用: %q", lrc)
	}
	twoOff := []float64{10, 20, 19.5, 30, 29, 40}
	if _, ok := vibeSyncedLRC(1, syncBody(twoOff, len(twoOff))); ok {
		t.Error("丢两句就算时间轴乱了")
	}
	if _, ok := vibeSyncedLRC(1, syncBody([]float64{0, 0, 0, 0, 0}, 5)); ok {
		t.Error("一句都没丢、时间戳全挤在一处的不算带时间轴")
	}
}

// 搜索 401 / 403 / 451 报 vibe_rejected(补查轮不再问它)、算没问成、不进查无缓存;之后正常答了(含查无)清掉;5xx、429 不报。
func TestVibeSearchRejectedReportsFailure(t *testing.T) {
	p := vibeProvider{}
	for _, status := range []int{http.StatusUnauthorized, http.StatusForbidden, http.StatusUnavailableForLegalReasons} {
		withVibeCaches(t)
		n := 0
		withKugouFakeReq(t, func(*http.Request, string) (int, string) {
			n++
			return status, "<html>denied</html>"
		})
		ctx, sub := withLyricSubFetch(qqRoundCtx())
		resolveVibeLyric(ctx, "Someone", "Song", "Song", 200)
		if p.DiagnosedFailure() != lyricFailureReasonVibeRejected || p.QueryIndependentFailure() != lyricFailureReasonVibeRejected {
			t.Errorf("%d:应报 vibe_rejected,实际 %q / %q", status, p.DiagnosedFailure(), p.QueryIndependentFailure())
		}
		if sub.complete(ctx) || n != 1 {
			t.Errorf("%d:被拒算没问成、不再搜下一组,complete=%v、%d 个请求", status, sub.complete(ctx), n)
		}
		vibeLyric(qqRoundCtx(), "Someone", "Song", "Song", 200)
		if vibeNoneCache.len() != 0 {
			t.Errorf("%d:被拒不进查无缓存", status)
		}
		withKugouFakeReq(t, func(*http.Request, string) (int, string) { return http.StatusOK, vibeTestdata(t, "search-none.json") })
		vibeLyric(qqRoundCtx(), "Someone", "Song 2", "Song", 200)
		if p.DiagnosedFailure() != "" {
			t.Errorf("%d 之后正常答了(查无)该清掉,实际 %q", status, p.DiagnosedFailure())
		}
	}
	for _, status := range []int{http.StatusBadGateway, http.StatusTooManyRequests} {
		withVibeCaches(t)
		withKugouFakeReq(t, func(*http.Request, string) (int, string) { return status, "" })
		vibeLyric(qqRoundCtx(), "Someone", "Song", "Song", 200)
		if p.DiagnosedFailure() != "" || vibeNoneCache.len() != 0 {
			t.Errorf("%d 不算拒绝、也不进查无缓存,实际 %q", status, p.DiagnosedFailure())
		}
	}
	// 搜索 404 不是答了没有(只有取词的 404 是):不清原因、不进查无缓存。
	withVibeCaches(t)
	vibeSetLastFailure(lyricFailureReasonVibeRejected)
	withKugouFakeReq(t, func(*http.Request, string) (int, string) {
		return http.StatusNotFound, vibeTestdata(t, "lyric-404.json")
	})
	vibeLyric(qqRoundCtx(), "Someone", "Song", "Song", 200)
	if p.DiagnosedFailure() != lyricFailureReasonVibeRejected || vibeNoneCache.len() != 0 {
		t.Errorf("搜索 404:原因留着、不进查无缓存,实际 %q、%d 条", p.DiagnosedFailure(), vibeNoneCache.len())
	}

	// 同一个接口连着被拒 endpointTripAfter 次之后停发;中间正常答了一次就从头数。
	withVibeCaches(t)
	rejecting := true
	f := withKugouFakeReq(t, func(*http.Request, string) (int, string) {
		if rejecting {
			return http.StatusForbidden, ""
		}
		return http.StatusOK, vibeTestdata(t, "search-none.json")
	})
	const target = "https://apis.naver.com/vibeWeb/musicapiweb/v4/search/track"
	for i := range endpointTripAfter - 1 {
		vibeLyric(qqRoundCtx(), "Someone", fmt.Sprint("Before ", i), "", 200)
	}
	rejecting = false
	vibeLyric(qqRoundCtx(), "Someone", "Accepted", "", 200)
	rejecting = true
	for i := range endpointTripAfter - 1 {
		vibeLyric(qqRoundCtx(), "Someone", fmt.Sprint("After ", i), "", 200)
	}
	// 正常答的那一首是查无,两组检索词各搜一次。
	if sent, want := f.count(target), 2*(endpointTripAfter-1)+2; sent != want {
		t.Errorf("中间正常答了一次就从头数,一直没停发:该发 %d 次,实际 %d", want, sent)
	}
	for i := range 3 {
		vibeLyric(qqRoundCtx(), "Someone", fmt.Sprint("Trip ", i), "", 200)
	}
	if sent, want := f.count(target), 2*(endpointTripAfter-1)+2+1; sent != want {
		t.Errorf("连着被拒 %d 次后该停发:该发 %d 次,实际 %d", endpointTripAfter, want, sent)
	}
}

// 取词的 403:应答体是 NO_PERMISSON(19 禁)才算答了没有;网关 / WAF 的 403、401、451 是被拒,报 vibe_rejected、算没问成,
// 后面几名也不再取。404 是答了没有。
func TestVibeLyricForbiddenNeedsAdultCode(t *testing.T) {
	p := vibeProvider{}
	for _, c := range []struct {
		name         string
		status       int
		body         string
		wantComplete bool
		wantReason   string
		wantFetches  int
	}{
		{"403 NO_PERMISSON", http.StatusForbidden, `{"response":{"message":{"apiStatusCode":"NO_PERMISSON","text":"x"}}}`, true, "", 2},
		{"404", http.StatusNotFound, vibeTestdata(t, "lyric-404.json"), true, "", 2},
		{"403 网页", http.StatusForbidden, "<html><body>Access Denied</body></html>", false, lyricFailureReasonVibeRejected, 1},
		{"403 别的码", http.StatusForbidden, `{"response":{"message":{"apiStatusCode":"BLOCKED"}}}`, false, lyricFailureReasonVibeRejected, 1},
		{"401", http.StatusUnauthorized, "", false, lyricFailureReasonVibeRejected, 1},
		{"451", http.StatusUnavailableForLegalReasons, "", false, lyricFailureReasonVibeRejected, 1},
	} {
		withVibeCaches(t)
		fetches := 0
		withKugouFakeReq(t, func(_ *http.Request, target string) (int, string) {
			switch {
			case vibeIsSearchTarget(target):
				return http.StatusOK, vibeTestSearch
			case strings.HasSuffix(target, "/vibe/v4/lyric/11"):
				fetches++
				return c.status, c.body
			}
			fetches++
			return http.StatusOK, vibeTestSync
		})
		ctx, sub := withLyricSubFetch(qqRoundCtx())
		r := resolveVibeLyric(ctx, "IU", "밤편지", "", 253)
		if sub.complete(ctx) != c.wantComplete || p.DiagnosedFailure() != c.wantReason || fetches != c.wantFetches {
			t.Errorf("%s:complete=%v、原因 %q、取词 %d 次,期望 %v、%q、%d", c.name, sub.complete(ctx), p.DiagnosedFailure(), fetches,
				c.wantComplete, c.wantReason, c.wantFetches)
		}
		if c.wantComplete && r.album != "Palette" {
			t.Errorf("%s:第一名答了没有,退到第二名: %+v", c.name, r)
		}
	}
}

// 答了 200 却不是认识的形状:报 vibe_endpoint_changed,算没问成、不进查无缓存,不再往下问;空应答体报 vibe_rejected。
// 正常的查无(只有 trackTotalCount)不报。
func TestVibeEndpointChanged(t *testing.T) {
	p := vibeProvider{}
	for _, c := range []struct {
		name         string
		search, lyr  string
		wantReason   string
		wantRequests int
	}{
		{"搜索回网页", "<html><body>maintenance</body></html>", "", lyricFailureReasonVibeEndpointChanged, 1},
		{"搜索换了结构", `{"response":{"result":{"trackResult":{"tracks":[]}}}}`, "", lyricFailureReasonVibeEndpointChanged, 1},
		{"搜索回错误体", `{"response":{"error":{"code":"E1"}}}`, "", lyricFailureReasonVibeEndpointChanged, 1},
		{"搜索 tracks 换了类型", `{"response":{"result":{"tracks":{"items":[]}}}}`, "", lyricFailureReasonVibeEndpointChanged, 1},
		{"搜索空应答体", " ", "", lyricFailureReasonVibeRejected, 1},
		{"取词没有 lyric", vibeTestSearch, `{"response":{"result":{"lyrics":{}}}}`, lyricFailureReasonVibeEndpointChanged, 2},
		{"取词回网页", vibeTestSearch, "<html></html>", lyricFailureReasonVibeEndpointChanged, 2},
		{"取词空应答体", vibeTestSearch, "", lyricFailureReasonVibeRejected, 2},
	} {
		withVibeCaches(t)
		n := 0
		withKugouFakeReq(t, func(_ *http.Request, target string) (int, string) {
			n++
			if vibeIsSearchTarget(target) {
				return http.StatusOK, c.search
			}
			return http.StatusOK, c.lyr
		})
		r := vibeLyric(qqRoundCtx(), "IU", "밤편지", "", 253)
		if r.lyrics != "" || p.DiagnosedFailure() != c.wantReason || p.QueryIndependentFailure() != c.wantReason {
			t.Errorf("%s:应报 %q,实际 %q / %q(%+v)", c.name, c.wantReason, p.DiagnosedFailure(), p.QueryIndependentFailure(), r)
		}
		if n != c.wantRequests || vibeNoneCache.len() != 0 {
			t.Errorf("%s:不再往下问、不进查无缓存,实际 %d 个请求、查无缓存 %d 条", c.name, n, vibeNoneCache.len())
		}
	}

	withVibeCaches(t)
	vibeSetLastFailure(lyricFailureReasonVibeEndpointChanged)
	withKugouFakeReq(t, func(*http.Request, string) (int, string) { return http.StatusOK, vibeTestdata(t, "search-none.json") })
	vibeLyric(qqRoundCtx(), "IU", "밤편지", "", 253)
	if p.DiagnosedFailure() != "" || vibeNoneCache.len() != 1 {
		t.Errorf("真实的查无应答(没有 tracks 键)是正常答了:清掉原因、进查无缓存,实际 %q、%d 条", p.DiagnosedFailure(), vibeNoneCache.len())
	}
}

// 请求都问成了、没拿到词的结论缓存 30 分钟;时长抖动以内命中,换时长、不知道时长、过期重问;没问成的不进,有词的进的是另一份缓存。
func TestVibeNoneCache(t *testing.T) {
	now := withTTLCacheClock(t)
	withVibeCaches(t)
	n := 0
	mode := "none"
	withKugouFakeReq(t, func(_ *http.Request, target string) (int, string) {
		n++
		switch mode {
		case "502":
			return http.StatusBadGateway, ""
		case "fetch502":
			if !vibeIsSearchTarget(target) {
				return http.StatusBadGateway, ""
			}
			return http.StatusOK, vibeTestSearch
		case "fetch404":
			if !vibeIsSearchTarget(target) {
				return http.StatusNotFound, vibeTestdata(t, "lyric-404.json")
			}
			return http.StatusOK, vibeTestSearch
		case "hit":
			if vibeIsSearchTarget(target) {
				return http.StatusOK, vibeTestSearch
			}
			return http.StatusOK, vibeTestSync
		}
		return http.StatusOK, vibeTestdata(t, "search-none.json")
	})
	ask := func(dur float64) vibeResult { return vibeLyric(qqRoundCtx(), "IU", "밤편지", "", dur) }
	steps := []struct {
		name  string
		dur   float64
		after time.Duration
		want  int
	}{
		{"第一次:带歌手、只按歌名各搜一次", 253, 0, 2},
		{"再问:命中", 253, 0, 0},
		{"时长抖动 1.5 秒以内:命中", 254.5, 0, 0},
		{"29 分钟后:还命中", 253, 29 * time.Minute, 0},
		{"再过 2 分钟过期:重问", 253, 2 * time.Minute, 2},
		{"换了时长:重问", 263, 0, 2},
		{"不知道时长:另一个键", 0, 0, 2},
		{"知道时长的那份不受影响", 263, 0, 0},
	}
	for _, s := range steps {
		*now = now.Add(s.after)
		before := n
		if r := ask(s.dur); r.lyrics != "" {
			t.Fatalf("%s:不该有词 %+v", s.name, r)
		}
		if got := n - before; got != s.want {
			t.Errorf("%s:发了 %d 个请求,该是 %d", s.name, got, s.want)
		}
	}

	for _, m := range []string{"502", "fetch502"} {
		vibeNoneCache.reset()
		mode = m
		before := n
		ask(253)
		first := n - before
		ask(253)
		if got := n - before - first; first == 0 || got == 0 {
			t.Errorf("%s:没问成的不进缓存,第二次照问,两次各 %d / %d 个", m, first, got)
		}
	}

	vibeNoneCache.reset()
	mode = "fetch404"
	ask(253)
	before := n
	ask(253)
	if n != before {
		t.Error("取词都答了没有(404)也是问成了、没拿到词,进查无缓存")
	}

	vibeNoneCache.reset()
	mode = "hit"
	if r := ask(253); r.lyrics == "" {
		t.Fatal("该取到词")
	}
	if vibeNoneCache.len() != 0 {
		t.Error("有词的不进查无缓存")
	}
}

// 歌手为空(空白也算)一个请求都不发。
func TestVibeEmptyArtistNoRequest(t *testing.T) {
	withVibeCaches(t)
	n := 0
	withKugouFakeReq(t, func(_ *http.Request, target string) (int, string) {
		n++
		if vibeIsSearchTarget(target) {
			return http.StatusOK, vibeTestSearch
		}
		return http.StatusOK, vibeTestSync
	})
	for _, artist := range []string{"", "  "} {
		if r := vibeLyric(qqRoundCtx(), artist, "밤편지", "밤편지", 253); r.lyrics != "" {
			t.Errorf("歌手 %q:不该交词 %+v", artist, r)
		}
	}
	if n != 0 {
		t.Errorf("歌手为空不发请求,实际 %d 个", n)
	}
}

// 时长闸:差过 12%(sourceDurationFits)或差过 8 秒都不收,两道都要过。
func TestVibeDurationGate(t *testing.T) {
	score := func(local, cand float64) int {
		it := vibeItem("Song", "Someone", "Song", fmt.Sprintf("%02d:%02d", int(cand)/60, int(cand)%60))
		return vibeCandidateScore(it, "Someone", "Song", "Song", local)
	}
	for _, c := range []struct {
		local, cand float64
		ok          bool
		why         string
	}{
		{30, 36, false, "短曲差 6 秒(17%)过不了 12%"},
		{40, 48, false, "差 8 秒(17%)过不了 12%"},
		{30, 33, true, "短曲差 3 秒(9%)"},
		{60, 66, true, "差 6 秒(9%)"},
		{300, 309, false, "差 9 秒(3%)过不了 8 秒"},
		{300, 307, true, "差 7 秒(2%)"},
		{0, 36, true, "本地不知道时长不比"},
	} {
		if got := score(c.local, c.cand) >= 0; got != c.ok {
			t.Errorf("%s:本地 %.0f 秒、候选 %.0f 秒,收=%v", c.why, c.local, c.cand, got)
		}
	}
}

// 按名次逐条取词:第一名带同步就不取后面的;第一名只有纯文本、答了没有、没问成时才取下一名。
func TestVibeFetchesOnlyUntilFirstSynced(t *testing.T) {
	for _, c := range []struct {
		name      string
		first     func() (int, string)
		wantAlbum string
		wantFetch []string
	}{
		{"第一名带同步", func() (int, string) { return http.StatusOK, vibeTestSync }, "밤편지", []string{"11"}},
		{"第一名只有纯文本", func() (int, string) { return http.StatusOK, vibeParityPlain }, "Palette", []string{"11", "12"}},
		{"第一名时间轴乱了", func() (int, string) { return http.StatusOK, vibeTestdata(t, "lyric-72972-reversed.json") }, "Palette", []string{"11", "12"}},
		{"第一名 404", func() (int, string) { return http.StatusNotFound, vibeTestdata(t, "lyric-404.json") }, "Palette", []string{"11", "12"}},
		{"第一名 502", func() (int, string) { return http.StatusBadGateway, "" }, "Palette", []string{"11", "12"}},
	} {
		withVibeCaches(t)
		var fetched []string
		withKugouFakeReq(t, func(_ *http.Request, target string) (int, string) {
			if vibeIsSearchTarget(target) {
				return http.StatusOK, vibeTestSearch
			}
			id := target[strings.LastIndex(target, "/")+1:]
			fetched = append(fetched, id)
			if id == "11" {
				return c.first()
			}
			return http.StatusOK, vibeTestSync
		})
		r := resolveVibeLyric(qqRoundCtx(), "IU", "밤편지", "", 253)
		if r.album != c.wantAlbum || r.plainOnly || strings.Join(fetched, ",") != strings.Join(c.wantFetch, ",") {
			t.Errorf("%s:交 %q(plain=%v)、取词 %v,期望 %q、%v", c.name, r.album, r.plainOnly, fetched, c.wantAlbum, c.wantFetch)
		}
	}
}

func TestVibeCacheKeyDurationKnown(t *testing.T) {
	if a, b := vibeCacheKey("A", "T", "Al", 200), vibeCacheKey("A", "T", "Al", 0); a == b || a != "A|T|Al|1" || b != "A|T|Al|0" {
		t.Errorf("时长知不知道分两个键: %q / %q", a, b)
	}
	if vibeCacheKey("A", "T", "Al", 200) != vibeCacheKey("A", "T", "Al", 231) {
		t.Error("具体秒数不进键(由 sameAskedDuration 管)")
	}
}
