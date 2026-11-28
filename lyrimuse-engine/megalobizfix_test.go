package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
)

// Megalobiz 审查第 1～11 条的修法。真实应答精简后在 testdata/megalobiz/(正文换成占位句,时间戳和时间戳碎片原样)。见 09 章决策 487。

func megalobizTestdata(t *testing.T, name string) string {
	t.Helper()
	b, err := os.ReadFile("testdata/megalobiz/" + name)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// megalobizLRCJSON:一份取词应答,每句一行占位正文,起点从 startMs 起每 stepMs 一句。
func megalobizLRCJSON(id int64, n, startMs, stepMs int, text string) string {
	var lines []string
	for i := 0; i < n; i++ {
		lines = append(lines, fmt.Sprintf(`{"time_ms":%d,"text":"%s %d"}`, startMs+i*stepMs, text, i+1))
	}
	return fmt.Sprintf(`{"id":%d,"url":"https://megalobiz.com/lrc/%d/x","lines":[%s],"lrc":""}`, id, id, strings.Join(lines, ","))
}

// megalobizFetchedIDs 记下按顺序取过词的 id。
type megalobizFetchLog struct {
	mu       sync.Mutex
	searches int
	fetched  []string
}

func (l *megalobizFetchLog) note(target string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if strings.HasSuffix(target, "/search") {
		l.searches++
		return
	}
	if i := strings.LastIndex(target, "/lrc/"); i >= 0 {
		l.fetched = append(l.fetched, target[i+len("/lrc/"):])
	}
}

func (l *megalobizFetchLog) snapshot() (int, []string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.searches, slices.Clone(l.fetched)
}

// withMegalobizFake:搜索都回 search,取词按 id 查 sheets(没有的回 404)。
func withMegalobizFake(t *testing.T, search string, sheets map[string]string) *megalobizFetchLog {
	t.Helper()
	log := &megalobizFetchLog{}
	withKugouFakeReq(t, func(r *http.Request, target string) (int, string) {
		log.note(target)
		if strings.HasSuffix(target, "/search") {
			return http.StatusOK, search
		}
		if i := strings.LastIndex(target, "/lrc/"); i >= 0 {
			if body, ok := sheets[target[i+len("/lrc/"):]]; ok {
				return http.StatusOK, body
			}
		}
		return http.StatusNotFound, `{"error":"not_found"}`
	})
	return log
}

// ① 没有别家正文互证的 Megalobiz 候选判废,别家都没有词时同样;有一家互证就照常。别的源不受影响。

func TestMegalobizRequiresPeerConsensus(t *testing.T) {
	const artist, title, album, dur = "Artist", "Song", "", 220.0
	mgz := lyricSourceResult{lyr: peerNoLyricsTestLRC("Dada", 0), matchTitle: "Song", matchArtist: "Artist", srcDur: 220}
	peer := lyricSourceResult{lyr: peerNoLyricsTestLRC("Dada", 300), matchTitle: "Song", matchArtist: "Artist", srcDur: 220}
	var otherLRC strings.Builder
	for i := 0; i < 20; i++ {
		otherLRC.WriteString(formatLRCStamp((10+i*10)*1000) + fmt.Sprintf("Quiet river %d flows %c beneath the stars\n", i, rune('K'+i)))
	}
	other := lyricSourceResult{lyr: otherLRC.String(), matchTitle: "Song", matchArtist: "Artist", srcDur: 220}
	for _, c := range []struct {
		name     string
		raw      map[string]lyricSourceResult
		rejected bool
	}{
		{"只有它一家", map[string]lyricSourceResult{"megalobiz": mgz}, true},
		{"别家有词、对不上", map[string]lyricSourceResult{"megalobiz": mgz, "lrclib": other}, true},
		{"有一家正文一致", map[string]lyricSourceResult{"megalobiz": mgz, "lrclib": peer}, false},
	} {
		scored := rankLyricSourceResults(artist, title, album, dur, c.raw)
		score, kind := peerNoLyricsVerdict(t, scored, "megalobiz")
		if got := score == -1 && kind == scoreRejectNoPeerConsensus; got != c.rejected {
			t.Errorf("%s:判废=%v,期望 %v(%d %q)", c.name, got, c.rejected, score, kind)
		}
		if best := pickLyricCandidate(scored); c.rejected && best != nil && best.Source == "megalobiz" {
			t.Errorf("%s:判废的候选不能当选", c.name)
		}
	}
	// 不带这个开关的源照旧:同样一家独有,LRCLIB、VIBE 那份不动。
	for _, src := range []string{"lrclib", "vibe"} {
		scored := rankLyricSourceResults(artist, title, album, dur, map[string]lyricSourceResult{src: mgz})
		if score, kind := peerNoLyricsVerdict(t, scored, src); score < 0 || kind == scoreRejectNoPeerConsensus {
			t.Errorf("%s 不带开关,一家独有照常: %d %q", src, score, kind)
		}
	}
}

// 多轮合并:Megalobiz 在原串轮一家独有(判废),变体轮捞回正文一致的一家,合并后能用;变体轮什么都没有时照旧判废。
func TestMegalobizRequiresPeerConsensusMergedRounds(t *testing.T) {
	const artist, title, album, dur = "Artist", "Song", "", 220.0
	base := rankLyricSourceResults(artist, title, album, dur, map[string]lyricSourceResult{
		"megalobiz": {lyr: peerNoLyricsTestLRC("Dada", 0), matchTitle: "Song", matchArtist: "Artist", srcDur: 220}})
	if score, kind := peerNoLyricsVerdict(t, base, "megalobiz"); score != -1 || kind != scoreRejectNoPeerConsensus {
		t.Fatalf("前提:原串轮一家独有判废,实际 %d %q", score, kind)
	}
	extra := rankLyricSourceResults(artist, title, album, dur, map[string]lyricSourceResult{
		"lrclib": {lyr: peerNoLyricsTestLRC("Dada", 300), matchTitle: "Song", matchArtist: "Artist", srcDur: 220}})
	merged := mergeLyricCandidateRounds(artist, title, album, dur, base, extra)
	if score, _ := peerNoLyricsVerdict(t, merged, "megalobiz"); score < 0 {
		t.Errorf("变体轮捞回互证的一家:合并后能用,实际 %d", score)
	}
	merged = mergeLyricCandidateRounds(artist, title, album, dur, base, nil)
	if score, kind := peerNoLyricsVerdict(t, merged, "megalobiz"); score != -1 || kind != scoreRejectNoPeerConsensus {
		t.Errorf("变体轮没有:照旧判废,实际 %d %q", score, kind)
	}
}

func TestProviderRegistryRequiresPeerConsensus(t *testing.T) {
	got := registryNameSet(func(d *ProviderDescriptor) bool { return d.RequiresPeerConsensus })
	if len(got) != 1 || !got[lyricSourceMegalobiz] {
		t.Errorf("只有 megalobiz 带 RequiresPeerConsensus: %v", sortedKeys(got))
	}
	if !lyricProviders().sourceRequiresPeerConsensus(lyricSourceMegalobiz) || lyricProviders().sourceRequiresPeerConsensus("nope") {
		t.Error("生产代码读到的跟描述符一致")
	}
}

// ② 搜到过署名是别人的同名同长条目时,歌手栏空的不收(理查德·艾斯利那首:5 条署名 Rick Astley、3 条没署名,其中第一条是西语译文;
// Marracash《LORO》:没署名那条是 TRI.BE 的同名歌)。本地歌手对得上署名时没署名的照收、排在有署名的后面。
func TestMegalobizNoArtistShadowedByOthersCredit(t *testing.T) {
	for _, c := range []struct {
		name, search, artist, title string
		dur                         float64
	}{
		{"理查德·艾斯利", "search-rick.json", "理查德·艾斯利", "Never Gonna Give You Up", 213.061},
		{"LORO", "search-loro.json", "Marracash", "LORO", 198.187},
	} {
		resetMegalobizCacheForTest(t)
		log := withMegalobizFake(t, megalobizTestdata(t, c.search), map[string]string{})
		ctx, sub := withLyricSubFetch(qqRoundCtx())
		r := resolveMegalobizLyric(ctx, c.artist, c.title, "", c.dur)
		if _, fetched := log.snapshot(); r.lyrics != "" || len(fetched) != 0 {
			t.Errorf("%s:没署名的不收、一份都不取: %+v 取了 %v", c.name, r, fetched)
		}
		if !sub.complete(ctx) {
			t.Errorf("%s:都问成了,算完整", c.name)
		}
	}
	resetMegalobizCacheForTest(t)
	sheet := megalobizLRCJSON(152987, 10, 1000, 3000, "Line")
	log := withMegalobizFake(t, megalobizTestdata(t, "search-rick.json"), map[string]string{"152987": sheet})
	r := resolveMegalobizLyric(qqRoundCtx(), "Rick Astley", "Never Gonna Give You Up", "", 213.061)
	if _, fetched := log.snapshot(); r.lyrics == "" || len(fetched) != 1 || fetched[0] != "152987" {
		t.Errorf("本地歌手对得上署名:挑时长最近的署名条目: 取了 %v", fetched)
	}
	items := []megalobizSearchItem{{ID: 1, Title: "Song", Artist: "Someone Else", Duration: 201.5}, {ID: 2, Title: "Song", Duration: 200.2}}
	if !megalobizTitleCreditedToOthers(items, "Artist", "Song", 200) {
		t.Error("同名、差 2 秒内、署名是别人:算")
	}
	for name, its := range map[string][]megalobizSearchItem{
		"署名是本地歌手":    {{ID: 1, Title: "Song", Artist: "Artist", Duration: 200}},
		"时长差超过 2 秒":  {{ID: 1, Title: "Song", Artist: "Someone Else", Duration: 197}},
		"歌名不同":       {{ID: 1, Title: "Other Song", Artist: "Someone Else", Duration: 200}},
		"没署名":        {{ID: 1, Title: "Song", Duration: 200}},
		"别人的、不知道时长":  {{ID: 1, Title: "Song", Artist: "Someone Else"}},
		"拆出来的署名是本地的": {{ID: 1, Title: "Artist - Song", Duration: 200}},
	} {
		if megalobizTitleCreditedToOthers(its, "Artist", "Song", 200) {
			t.Errorf("%s:不算", name)
		}
	}
	// 带歌手那条只搜到署名是别人的,只按歌名那条只剩没署名的:照样不收。
	resetMegalobizCacheForTest(t)
	split := &megalobizFetchLog{}
	withKugouFakeReq(t, func(r *http.Request, target string) (int, string) {
		split.note(target)
		if strings.HasSuffix(target, "/lrc/47975") {
			return http.StatusOK, megalobizLRCJSON(47975, 10, 1000, 3000, "Line")
		}
		if r.URL.Query().Get("artist") != "" {
			return http.StatusOK, `{"results":[{"id":152987,"title":"Never Gonna Give You Up","artist":"Rick Astley","duration":213.65}]}`
		}
		return http.StatusOK, `{"results":[{"id":47975,"title":"Never Gonna Give You Up","artist":"","duration":212.14}]}`
	})
	if r := resolveMegalobizLyric(qqRoundCtx(), "理查德·艾斯利", "Never Gonna Give You Up", "", 213.061); r.lyrics != "" {
		t.Errorf("前一条检索词见过别人的署名,后一条的没署名照样不收: %+v", r)
	}
	if searches, fetched := split.snapshot(); searches != 2 || len(fetched) != 0 {
		t.Errorf("两条检索词都问、一份不取: 搜 %d 取 %v", searches, fetched)
	}
	if !megalobizTitleCreditedToOthers([]megalobizSearchItem{{ID: 1, Title: "Someone Else - Song", Duration: 200}}, "Artist", "Song", 200) {
		t.Error("从歌名拆出来的署名是别人:算")
	}
}

// ② 同分几条:时长差得多的排后面;差距不到半秒时署名盖住本地歌手多的排前面(FINA:「Bad bunny」那份是英文译文,
// 「Bad Bunny & Young Miko」那份排在它后面只因为服务器顺序),不靠服务器顺序。
func TestMegalobizTieBreakByDiffAndCredit(t *testing.T) {
	resetMegalobizCacheForTest(t)
	sheets := map[string]string{}
	for _, id := range []string{"249064", "247848", "253273"} {
		sheets[id] = megalobizLRCJSON(1, 10, 1000, 3000, "Line")
	}
	log := withMegalobizFake(t, megalobizTestdata(t, "search-fina.json"), sheets)
	resolveMegalobizLyric(qqRoundCtx(), "Bad Bunny & Young Miko", "FINA", "nadie sabe lo que va a pasar mañana", 216.328)
	if _, fetched := log.snapshot(); len(fetched) != 1 || fetched[0] == "249064" {
		t.Errorf("FINA:先取署名盖住两位歌手的,实际取 %v", fetched)
	}
	search := `{"results":[{"id":1,"title":"Song","artist":"Artist","duration":200.9},{"id":2,"title":"Song","artist":"Artist","duration":200.1},` +
		`{"id":3,"title":"Song","artist":"Artist","duration":200.3}]}`
	near := `{"results":[{"id":1,"title":"Song","artist":"Artist","duration":200.4},{"id":2,"title":"Song","artist":"Artist","duration":200.1}]}`
	for _, c := range []struct {
		name, search, want string
	}{
		{"差距超过半秒:时长近的先取", search, "2"},
		{"差距不到半秒、署名一样:还是时长近的先取", near, "2"},
	} {
		resetMegalobizCacheForTest(t)
		log := withMegalobizFake(t, c.search, map[string]string{c.want: megalobizLRCJSON(1, 10, 1000, 3000, "Line")})
		resolveMegalobizLyric(qqRoundCtx(), "Artist", "Song", "", 200)
		if _, fetched := log.snapshot(); len(fetched) == 0 || fetched[0] != c.want {
			t.Errorf("%s:先取 %s,实际 %v", c.name, c.want, fetched)
		}
	}
	if cover := megalobizCreditCover("Bad Bunny & Young Miko", "Bad Bunny & Young Miko"); cover != 2 {
		t.Errorf("署名盖住两位: %d", cover)
	}
	if cover := megalobizCreditCover("Bad bunny", "Bad Bunny & Young Miko"); cover != 1 {
		t.Errorf("署名只盖住一位: %d", cover)
	}
}

// ③ 不是正在放的那首的重新匹配:Megalobiz 按后台档发,吃小时额度和每日留量;正在放的那首的重新匹配、手动搜索照旧前台。
// 别的源的请求不改档。
func TestMegalobizNonPlayingRematchUsesBackgroundBudget(t *testing.T) {
	resetSourceDayQuotaForTest(t)
	saved := enrichPlayingKey.Load()
	t.Cleanup(func() { enrichPlayingKey.Store(saved) })
	const key = "Artist|Mode de vie|"
	playing := key
	provider := megalobizProvider{desc: lyricProviders().descriptor(lyricSourceMegalobiz)}
	q := ProviderQuery{Artist: "Tiakola", Title: "Mode de vie", SourceTitle: "Mode de vie", DurationSecs: 190}
	rematch := func() context.Context {
		ctx, _ := withLyricSourceRound(withOtherTrackRoundUnlessPlaying(withManualLyricSearch(context.Background()), key))
		return ctx
	}
	manualSearch := func() context.Context {
		ctx, _ := withLyricSourceRound(withManualLyricSearch(context.Background()))
		return ctx
	}
	for _, c := range []struct {
		name    string
		limit   func(t *testing.T)
		playing bool
		ctx     func() context.Context
		sent    bool
	}{
		{"小时额度用完、不在放的歌重新匹配", megalobizUseUpHourlyBudget, false, rematch, false},
		{"每日剩 40、不在放的歌重新匹配", megalobizDayQuotaLeft(40), false, rematch, false},
		{"小时额度用完、正在放的那首重新匹配", megalobizUseUpHourlyBudget, true, rematch, true},
		{"每日剩 40、正在放的那首重新匹配", megalobizDayQuotaLeft(40), true, rematch, true},
		{"每日剩 40、手动搜索", megalobizDayQuotaLeft(40), false, manualSearch, true},
		{"额度够、不在放的歌重新匹配", func(*testing.T) {}, false, rematch, true},
	} {
		resetMegalobizCacheForTest(t)
		resetSourceDayQuotaForTest(t)
		log := withMegalobizFake(t, megalobizTestSearch, map[string]string{"323234": megalobizTestLRC})
		g := sharedHostGuard()
		g.rateFor, g.sourceBudget = hostRateFor, lyricSourceBudgetPerHour
		if c.playing {
			enrichPlayingKey.Store(&playing)
		} else {
			other := "x|y|z"
			enrichPlayingKey.Store(&other)
		}
		c.limit(t)
		provider.Resolve(c.ctx(), q, RoundEnv{})
		searches, _ := log.snapshot()
		if got := searches > 0; got != c.sent {
			t.Errorf("%s:发了 %d 个搜索,期望发=%v", c.name, searches, c.sent)
		}
	}
	other := "x|y|z"
	enrichPlayingKey.Store(&other)
	if outboundLaneOf(megalobizOutboundContext(rematch())) != laneBackground {
		t.Error("不在放的歌的重新匹配:Megalobiz 按后台档")
	}
	if outboundLaneOf(rematch()) == laneBackground {
		t.Error("这一轮本身不改档,别的源照旧")
	}
	for name, ctx := range map[string]context.Context{"手动搜索": manualSearch(), "播放侧轮次标了别的歌": withOtherTrackRound(withOnDemandLyricRound(context.Background())), "正在放的那首": func() context.Context {
		enrichPlayingKey.Store(&playing)
		defer enrichPlayingKey.Store(&other)
		return rematch()
	}(), "设置页测试": withOnDemandLyricRound(context.Background())} {
		if outboundLaneOf(megalobizOutboundContext(ctx)) == laneBackground {
			t.Errorf("%s:照旧前台", name)
		}
	}

	// 别的源:VIBE 的后台请求暂停着,同一个不在放的歌的重新匹配里它照样发(前台)。
	vibeSent := 0
	var mu sync.Mutex
	withKugouFakeReq(t, func(r *http.Request, target string) (int, string) {
		mu.Lock()
		vibeSent++
		mu.Unlock()
		return http.StatusOK, `{"response":{"result":{"trackTotalCount":0,"tracks":[]}}}`
	})
	sharedHostGuard().bgPause["apis.naver.com"] = &lyricSourceBackgroundPause{until: time.Now().Add(time.Hour), level: 1}
	_, _ = vibeSearch(rematch(), "x")
	if vibeSent != 1 {
		t.Errorf("别的源在不在放的歌的重新匹配里照旧前台:发了 %d 个", vibeSent)
	}
}

// ④ 搜索回 401 / 403 / 451、200 空应答体、200 网页报 megalobiz_rejected;200 解不开或不是认识的形状报 megalobiz_endpoint_changed。
// 都算没问成、不进答复缓存、这一轮不问下一条检索词;真实查无清掉原因、照常存。
func TestMegalobizSearchFailuresAreClassified(t *testing.T) {
	clearLyricSourceFailuresForTest(t)
	const cloudflare = "<!DOCTYPE html><html><head><title>Just a moment...</title></head><body>Checking your browser</body></html>"
	for _, c := range []struct {
		name   string
		status int
		body   string
		reason string
	}{
		{"401", http.StatusUnauthorized, `{"error":"unauthorized"}`, lyricFailureReasonMegalobizRejected},
		{"403", http.StatusForbidden, cloudflare, lyricFailureReasonMegalobizRejected},
		{"451", http.StatusUnavailableForLegalReasons, "", lyricFailureReasonMegalobizRejected},
		{"200 空应答体", http.StatusOK, "  ", lyricFailureReasonMegalobizRejected},
		{"200 人机验证页", http.StatusOK, cloudflare, lyricFailureReasonMegalobizRejected},
		{"200 不是 JSON", http.StatusOK, "maintenance", lyricFailureReasonMegalobizEndpointChanged},
		{"200 没有 results", http.StatusOK, `{"data":{"items":[]}}`, lyricFailureReasonMegalobizEndpointChanged},
		{"200 维护中", http.StatusOK, `{"error":"maintenance"}`, lyricFailureReasonMegalobizEndpointChanged},
		{"200 results 换了类型", http.StatusOK, `{"results":{"items":[]}}`, lyricFailureReasonMegalobizEndpointChanged},
		{"200 字段换了类型", http.StatusOK, `{"results":[{"id":"x1","title":"Song"}]}`, lyricFailureReasonMegalobizEndpointChanged},
	} {
		resetMegalobizCacheForTest(t)
		megalobizSetLastFailure("")
		f := withKugouFakeReq(t, func(r *http.Request, target string) (int, string) { return c.status, c.body })
		ctx, sub := withLyricSubFetch(qqRoundCtx())
		resolveMegalobizLyric(ctx, "Artist", "Song Title", "", 200)
		if got := megalobizLastFailureNow(); got != c.reason {
			t.Errorf("%s:原因 %q,期望 %q", c.name, got, c.reason)
		}
		if got := (megalobizProvider{}).DiagnosedFailure(); got != c.reason {
			t.Errorf("%s:FailureDiagnoser 报 %q", c.name, got)
		}
		if n := f.count(megalobizAPIBase + "/search"); n != 1 {
			t.Errorf("%s:这一轮只问第一条检索词,实际 %d 次", c.name, n)
		}
		if sub.complete(ctx) {
			t.Errorf("%s:没问成,不算完整", c.name)
		}
		megalobizLyric(qqRoundCtx(), "Artist", "Song Title", "", 200)
		if n := f.count(megalobizAPIBase + "/search"); n != 2 {
			t.Errorf("%s:不进答复缓存,再问照发,实际共 %d 次", c.name, n)
		}
	}
	// 真实查无:清掉原因,两条检索词都问,算完整,答复存下。
	resetMegalobizCacheForTest(t)
	megalobizSetLastFailure(lyricFailureReasonMegalobizEndpointChanged)
	f := withKugouFakeReq(t, func(r *http.Request, target string) (int, string) {
		return http.StatusOK, `{"query":{"title":"Song Title"},"count":0,"results":[]}`
	})
	ctx, sub := withLyricSubFetch(qqRoundCtx())
	resolveMegalobizLyric(ctx, "Artist", "Song Title", "", 200)
	if got := megalobizLastFailureNow(); got != "" || !sub.complete(ctx) || f.count(megalobizAPIBase+"/search") != 2 {
		t.Errorf("真实查无:原因 %q、完整 %v、搜索 %d 次", got, sub.complete(ctx), f.count(megalobizAPIBase+"/search"))
	}
	megalobizLyric(qqRoundCtx(), "Artist", "Song Title", "", 200)
	if n := f.count(megalobizAPIBase + "/search"); n != 2 {
		t.Errorf("查无 30 分钟内再问不发请求,实际共 %d 次", n)
	}
}

// ④ 取词:403、网页报被拒、停手;没有 lines 也没有 lrc 报变形;404 照旧是答了没有、换下一份。
func TestMegalobizLyricFetchFailures(t *testing.T) {
	clearLyricSourceFailuresForTest(t)
	search := `{"results":[{"id":11,"title":"Song","artist":"Artist","duration":200},{"id":12,"title":"Song","artist":"Artist","duration":201}]}`
	for _, c := range []struct {
		name     string
		status   int
		body     string
		reason   string
		fetches  int
		complete bool
	}{
		{"403", http.StatusForbidden, "", lyricFailureReasonMegalobizRejected, 1, false},
		{"200 网页", http.StatusOK, "<html>blocked</html>", lyricFailureReasonMegalobizRejected, 1, false},
		{"200 没有 lines 和 lrc", http.StatusOK, `{"id":11,"title":"Song"}`, lyricFailureReasonMegalobizEndpointChanged, 1, false},
		{"404 答了没有", http.StatusNotFound, megalobizTestdata(t, "lyric-404.json"), "", 2, true},
	} {
		resetMegalobizCacheForTest(t)
		megalobizSetLastFailure("")
		fetches := 0
		var mu sync.Mutex
		withKugouFakeReq(t, func(r *http.Request, target string) (int, string) {
			switch {
			case strings.HasSuffix(target, "/search"):
				return http.StatusOK, search
			case strings.HasSuffix(target, "/lrc/11"):
				mu.Lock()
				fetches++
				mu.Unlock()
				return c.status, c.body
			}
			mu.Lock()
			fetches++
			mu.Unlock()
			return http.StatusOK, megalobizLRCJSON(12, 10, 1000, 3000, "Line")
		})
		ctx, sub := withLyricSubFetch(qqRoundCtx())
		r := resolveMegalobizLyric(ctx, "Artist", "Song", "", 200)
		if got := megalobizLastFailureNow(); got != c.reason || fetches != c.fetches || sub.complete(ctx) != c.complete {
			t.Errorf("%s:原因 %q、取词 %d 次、完整 %v", c.name, got, fetches, sub.complete(ctx))
		}
		if (r.lyrics != "") != c.complete {
			t.Errorf("%s:结果 %+v", c.name, r)
		}
	}
}

// ④ 被拒连着来:搜索 403、200 网页各连 endpointTripAfter 次后接口熔断,后面的不再发。
func TestMegalobizRejectionsTripEndpointBreaker(t *testing.T) {
	clearLyricSourceFailuresForTest(t)
	for _, c := range []struct {
		name   string
		status int
		body   string
	}{{"403", http.StatusForbidden, ""}, {"200 网页", http.StatusOK, "<html>captcha</html>"}} {
		resetMegalobizCacheForTest(t)
		f := withKugouFakeReq(t, func(r *http.Request, target string) (int, string) { return c.status, c.body })
		for i := 0; i < endpointTripAfter+3; i++ {
			_, _ = megalobizSearch(qqRoundCtx(), fmt.Sprint("query ", i), "Artist", 200)
		}
		if n := f.count(megalobizAPIBase + "/search"); n != endpointTripAfter {
			t.Errorf("%s:连着被拒 %d 次后熔断,实际发了 %d 次", c.name, endpointTripAfter, n)
		}
	}
}

// ⑤ 上传者写在标题里的版本词:罗马字、译文、字幕、西语版、翻唱、改速、8D、TV Size 两边对称比;视频版、码率文件名时长卡到 2 秒。
func TestMegalobizUploadVersionWords(t *testing.T) {
	const artist, title, album, dur = "G-DRAGON", "Crayon", "One of a Kind - EP", 197.0
	score := func(cand string, d float64) int {
		return megalobizCandidateScore(megalobizSearchItem{ID: 1, Title: cand, Artist: "G-Dragon", Duration: d}, artist, title, album, dur)
	}
	for _, cand := range []string{
		"Crayon (크레용) (Easy Lyrics)", "Crayon (Romanized)", "Crayon (Romanization)", "Crayon (Traducción al Español)", "Crayon [Sub español]",
		"Crayon (Tradução)", "Crayon (Перевод)", "Crayon (Spanish Version)", "Crayon (Versión en español)", "Crayon (covered by Sarah)",
		"Crayon (Cover)", "Crayon (Sped Up)", "Crayon (Nightcore)", "Crayon (Slowed + Reverb)", "Crayon (8D Audio)", "Crayon (TV Size)",
		"Crayon (中文翻译)", "Crayon - Romanized", "Crayon (歌詞和訳)", "Crayon (가사번역)",
	} {
		if s := score(cand, dur); s >= 0 {
			t.Errorf("%q 应淘汰,得分 %d", cand, s)
		}
	}
	for _, cand := range []string{"Crayon", "Crayon (크레용)", "Crayon (Audio)", "Crayon (Lyrics)", "Crayon (Letra)"} {
		if s := score(cand, dur+3); s < 0 {
			t.Errorf("%q 照收", cand)
		}
	}
	// 两边都带同一个词的照收;本地带、候选没带的不收。
	if s := megalobizCandidateScore(megalobizSearchItem{ID: 1, Title: "Crayon (Sped Up)", Artist: "G-Dragon", Duration: 150}, artist, "Crayon (Sped Up)", "", 150); s < 0 {
		t.Errorf("两边都是改速版:照收 %d", s)
	}
	if s := megalobizCandidateScore(megalobizSearchItem{ID: 1, Title: "Crayon", Artist: "G-Dragon", Duration: 150}, artist, "Crayon (Sped Up)", "", 150); s >= 0 {
		t.Errorf("本地是改速版、候选不是:不收 %d", s)
	}
	if s := megalobizCandidateScore(megalobizSearchItem{ID: 1, Title: "Crayon", Artist: "G-Dragon", Duration: 150}, artist, title, "Crayon - Sped Up", 150); s >= 0 {
		t.Errorf("本地专辑「 - 」之后写着改速、候选没有:不收 %d", s)
	}
	if s := megalobizCandidateScore(megalobizSearchItem{ID: 1, Title: "Crayon", Artist: "G-Dragon", Duration: dur}, artist, title, "Covers (Cover Album)", dur); s >= 0 {
		t.Errorf("本地专辑写着翻唱、候选没有:不收 %d", s)
	}
	for _, c := range []struct {
		cand string
		d    float64
		ok   bool
	}{
		{"Crayon (Official Video)", dur + 1.5, true},
		{"Crayon (Official Video)", dur + 3, false},
		{"Crayon (Official Music Video)", dur - 2.5, false},
		{"Crayon (Video Oficial)", dur + 5, false},
		{"Crayon (Lyric Video)", dur + 2.5, false},
		{"Crayon [MV]", dur + 2.5, false},
		{"Crayon (Official Video)(MP3_160K)", dur + 2.1, false},
		{"Crayon (320kbps)", dur + 2.1, false},
		{"Crayon (Official Video)(MP3_160K)", dur + 0.4, true},
	} {
		if got := score(c.cand, c.d) >= 0; got != c.ok {
			t.Errorf("%q 差 %.1f 秒:收=%v,期望 %v", c.cand, c.d-dur, got, c.ok)
		}
	}
	if s := megalobizCandidateScore(megalobizSearchItem{ID: 1, Title: "Crayon (Official Video)", Artist: "G-Dragon", Duration: dur + 3}, artist, "Crayon (Official Video)", "", dur); s < 0 {
		t.Errorf("本地也是视频版:照常 8 秒 %d", s)
	}
	if s := megalobizCandidateScore(megalobizSearchItem{ID: 1, Title: "Crayon (Official Video)", Artist: "G-Dragon"}, artist, title, album, dur); s >= 0 {
		t.Errorf("视频版、候选没给时长:不收 %d", s)
	}
}

// ⑥ 本地歌名、歌手或专辑带汉字或假名,而这份歌词一个中日韩字都没有(拼音、罗马字):不交、取下一份。方大同《Love Song》那份是拼音。
func TestMegalobizSkipsRomanizedLyricsForCJKSong(t *testing.T) {
	var body struct {
		Query   json.RawMessage   `json:"query"`
		Results []json.RawMessage `json:"results"`
	}
	if err := json.Unmarshal([]byte(megalobizTestdata(t, "search-lovesong.json")), &body); err != nil {
		t.Fatal(err)
	}
	body.Results = append(body.Results, json.RawMessage(`{"id":9001,"title":"Love Song","artist":"Khalil Fong","duration":270.5}`))
	raw, _ := json.Marshal(body)
	han := megalobizLRCJSON(9001, 12, 1000, 3000, "我写了这首歌")
	sheets := map[string]string{"3865": megalobizTestdata(t, "lyric-3865-pinyin.json"), "9001": han}
	for _, c := range []struct {
		name, artist, title, album, want string
	}{
		{"专辑带汉字", "Khalil Fong", "Love Song", "未来", "9001"},
		{"歌手带汉字", "Khalil Fong & 方大同", "Love Song", "Future", "9001"},
		{"本地没有汉字、假名", "Khalil Fong", "Love Song", "Future", "3865"},
		{"专辑带假名", "Khalil Fong", "Love Song", "ラブソング", "9001"},
	} {
		resetMegalobizCacheForTest(t)
		log := withMegalobizFake(t, string(raw), sheets)
		ctx, sub := withLyricSubFetch(qqRoundCtx())
		r := resolveMegalobizLyric(ctx, c.artist, c.title, c.album, 269.293)
		_, fetched := log.snapshot()
		if len(fetched) == 0 || fetched[0] != "3865" || r.url != "https://megalobiz.com/lrc/"+c.want+"/love-song" && r.url != "https://megalobiz.com/lrc/"+c.want+"/x" {
			t.Errorf("%s:取了 %v、交 %q,期望交 %s", c.name, fetched, r.url, c.want)
		}
		if !sub.complete(ctx) {
			t.Errorf("%s:都问成了", c.name)
		}
	}
	// 本地带谚文的不算(韩国歌唱英文照交)。
	resetMegalobizCacheForTest(t)
	log := withMegalobizFake(t, string(raw), sheets)
	r := resolveMegalobizLyric(qqRoundCtx(), "Khalil Fong", "Love Song", "사랑", 269.293)
	if _, fetched := log.snapshot(); len(fetched) != 1 || r.lyrics == "" {
		t.Errorf("本地只带谚文:拼音那份照交,取了 %v", fetched)
	}
}

// ⑦ 正文杂物:句首时间戳碎片(含空格、time_ms 为 0 时用碎片里的时间)、整句网址;lrc 全文那条路留 offset、一句多个时间戳拆开、按时间排。
func TestMegalobizBuildLRCCleansBody(t *testing.T) {
	var hoy megalobizLRCBody
	if err := json.Unmarshal([]byte(megalobizTestdata(t, "lyric-277570-fragments.json")), &hoy); err != nil {
		t.Fatal(err)
	}
	lrc, dropped := megalobizBuildLRC(hoy)
	if dropped != 0 || strings.Contains(lrc, "[00: ") || strings.Contains(lrc, "[ 00:") || strings.Contains(lrc, "]]") || strings.Contains(lrc, "] ]") {
		t.Errorf("HOY COBRÉ:去掉句首碎片、一句不丢(丢 %d):\n%s", dropped, lrc)
	}
	for _, want := range []string{"[00:18.81]Placeholder line", "[01:35.11]Placeholder line"} {
		if !strings.Contains(lrc, want) {
			t.Errorf("HOY COBRÉ:time_ms 不是 0 的照用自己的时间,缺 %q", want)
		}
	}
	var fina megalobizLRCBody
	if err := json.Unmarshal([]byte(megalobizTestdata(t, "lyric-249064-fragments.json")), &fina); err != nil {
		t.Fatal(err)
	}
	if lrc, dropped := megalobizBuildLRC(fina); !strings.HasPrefix(lrc, "[00:34.63]Placeholder line 1\n") || dropped <= megalobizMaxDroppedLines {
		t.Errorf("FINA:开头 5 句 time_ms 是 0,用碎片里的时间,后面倒退的句子丢掉计数(丢 %d):%q", dropped, lrc[:min(len(lrc), 80)])
	}
	if got, _ := megalobizBuildLRC(megalobizLRCBody{Lines: []megalobizLine{{0, "[00:05.00][00:30.00]two stamps"}, {6000, "next"}}}); got != "[00:05.00]two stamps\n[00:06.00]next\n" {
		t.Errorf("句首几个碎片取第一个的时间: %q", got)
	}
	got, dropped := megalobizBuildLRC(megalobizLRCBody{Lines: []megalobizLine{
		{0, "https://lyricstranslate.com/en/Wham-Last-Christmas-lyrics.html"}, {500, "www.megalobiz.com"}, {800, "megalobiz.com"},
		{1000, "Last Christmas"}, {2000, "Mr.Brightside is a song"}, {3000, "I gave you my heart"},
	}})
	if got != "[00:01.00]Last Christmas\n[00:02.00]Mr.Brightside is a song\n[00:03.00]I gave you my heart\n" || dropped != 0 {
		t.Errorf("整句网址去掉: %q", got)
	}
	got, _ = megalobizBuildLRC(megalobizLRCBody{LRC: "[ar:A]\n[ti:T]\n[offset:+2000]\n[00:09.00]late\n[00:01.00][00:30.00]chorus\n[00:05.00]mid\nno stamp\n[00:07.00]www.megalobiz.com\n[00:08.00]~~~\n"})
	if got != "[offset:+2000]\n[00:01.00]chorus\n[00:05.00]mid\n[00:08.00]\n[00:09.00]late\n[00:30.00]chorus\n" {
		t.Errorf("lrc 全文: %q", got)
	}
}

// ⑦ 时间倒退丢掉超过一句的整份不用、换下一份;只丢一句的照用。
func TestMegalobizSkipsSheetDroppingLines(t *testing.T) {
	search := `{"results":[{"id":11,"title":"Song","artist":"Artist","duration":200},{"id":12,"title":"Song","artist":"Artist","duration":201}]}`
	back := func(id int, n int) string {
		var lines []string
		for i := 0; i < 12; i++ {
			ms := 10000 + i*5000
			if i >= 4 && i < 4+n {
				ms = 1000 + i*100
			}
			lines = append(lines, fmt.Sprintf(`{"time_ms":%d,"text":"line %d"}`, ms, i))
		}
		return fmt.Sprintf(`{"id":%d,"url":"https://megalobiz.com/lrc/%d/x","lines":[%s]}`, id, id, strings.Join(lines, ","))
	}
	for _, c := range []struct {
		name string
		n    int
		want string
	}{{"倒退 2 句", 2, "https://megalobiz.com/lrc/12/x"}, {"倒退 1 句", 1, "https://megalobiz.com/lrc/11/x"}} {
		resetMegalobizCacheForTest(t)
		withMegalobizFake(t, search, map[string]string{"11": back(11, c.n), "12": megalobizLRCJSON(12, 10, 1000, 3000, "Line")})
		if r := resolveMegalobizLyric(qqRoundCtx(), "Artist", "Song", "", 200); r.url != c.want {
			t.Errorf("%s:交 %q,期望 %q", c.name, r.url, c.want)
		}
	}
}

// ⑧ 歌手为空(空白也算)不发请求。
func TestMegalobizEmptyArtistSendsNothing(t *testing.T) {
	resetMegalobizCacheForTest(t)
	log := withMegalobizFake(t, megalobizTestSearch, map[string]string{"323234": megalobizTestLRC})
	for _, a := range []string{"", "  "} {
		if r := megalobizLyric(qqRoundCtx(), a, "Mode de vie", "", 190); r.lyrics != "" {
			t.Errorf("歌手 %q:不问", a)
		}
	}
	if searches, fetched := log.snapshot(); searches != 0 || len(fetched) != 0 {
		t.Errorf("歌手为空一个请求都不发: 搜 %d 取 %v", searches, fetched)
	}
}

// ⑨ 时长闸:12% 加 8 秒两道;候选没给时长时不判、没有时长分;取词时按应答里的时长再判一次。
func TestMegalobizDurationGate(t *testing.T) {
	s := func(cand, local float64) int {
		return megalobizCandidateScore(megalobizSearchItem{ID: 1, Title: "Song", Artist: "Artist", Duration: cand}, "Artist", "Song", "", local)
	}
	for _, c := range []struct {
		cand, local float64
		ok          bool
	}{
		{46, 40, false}, {57, 50, false}, {44, 40, true}, {208.5, 200, false}, {207.9, 200, true}, {30, 22, false},
	} {
		if got := s(c.cand, c.local) >= 0; got != c.ok {
			t.Errorf("本地 %.1f、候选 %.1f:收=%v,期望 %v", c.local, c.cand, got, c.ok)
		}
	}
	if unknown, known := s(0, 200), s(200, 200); unknown < 0 || unknown >= known {
		t.Errorf("候选没给时长:照收、排在有时长的后面: %d vs %d", unknown, known)
	}
	search := `{"results":[{"id":11,"title":"Song","artist":"Artist","duration":0},{"id":12,"title":"Song","artist":"Artist","duration":0}]}`
	sheet := func(id int, d float64) string {
		return strings.Replace(megalobizLRCJSON(int64(id), 10, 1000, 3000, "Line"), `"lines"`, fmt.Sprintf(`"duration":%v,"lines"`, d), 1)
	}
	resetMegalobizCacheForTest(t)
	withMegalobizFake(t, search, map[string]string{"11": sheet(11, 260), "12": sheet(12, 201)})
	if r := resolveMegalobizLyric(qqRoundCtx(), "Artist", "Song", "", 200); r.url != "https://megalobiz.com/lrc/12/x" || r.durationSecs != 201 {
		t.Errorf("应答里的时长过不了闸的不交,换下一份: %+v", r)
	}
}

// ⑩ 拆得开的歌名写法:「歌名 - 歌手」反着写、歌手栏有值时仍写「歌手 - 歌名」、开头的曲序、不带方括号的下载站前缀。
func TestMegalobizSongTitleForms(t *testing.T) {
	for _, c := range []struct{ raw, artist, local, localArtist, wantTitle, wantArtist string }{
		{"Never Gonna Give You Up - Rick Astley", "", "Never Gonna Give You Up", "Rick Astley", "Never Gonna Give You Up", "Rick Astley"},
		// 反着写的,拆出来的歌手对不上本地歌手时不拆。
		{"Never Gonna Give You Up - Rick Astley", "", "Never Gonna Give You Up", "理查德·艾斯利", "Never Gonna Give You Up - Rick Astley", ""},
		{"Rick Astley - Never Gonna Give You Up", "Rick Astley", "Never Gonna Give You Up", "Rick Astley", "Never Gonna Give You Up", "Rick Astley"},
		{"Never Gonna Give You Up - Rick Astley", "Rick Astley", "Never Gonna Give You Up", "Rick Astley", "Never Gonna Give You Up", "Rick Astley"},
		// 歌手栏写的是上传者:另一半对得上本地歌手才拆,歌手照用歌手栏(之后歌手闸照判)。
		{"Rick Astley - Never Gonna Give You Up", "uploader77", "Never Gonna Give You Up", "Rick Astley", "Never Gonna Give You Up", "uploader77"},
		{"Someone - Never Gonna Give You Up", "uploader77", "Never Gonna Give You Up", "Rick Astley", "Someone - Never Gonna Give You Up", "uploader77"},
		{"01 - Never Gonna Give You Up", "Rick Astley", "Never Gonna Give You Up", "Rick Astley", "Never Gonna Give You Up", "Rick Astley"},
		{"07. Never Gonna Give You Up", "", "Never Gonna Give You Up", "Rick Astley", "Never Gonna Give You Up", ""},
		// 歌名本身以数字开头的不动。
		{"7 Rings", "Ariana Grande", "7 rings", "Ariana Grande", "7 Rings", "Ariana Grande"},
		{"y2mate.com - MAGNETIC", "RAIN", "MAGNETIC", "RAIN", "MAGNETIC", "RAIN"},
		{"Y2Mate.com - RAIN - MAGNETIC", "", "MAGNETIC", "RAIN", "MAGNETIC", "RAIN"},
		{"[SPOTDOWNLOADER.COM] Обійми", "", "Обійми", "x", "Обійми", ""},
	} {
		title, artist := megalobizSongTitle(c.raw, c.artist, c.local, c.localArtist)
		if title != c.wantTitle || artist != c.wantArtist {
			t.Errorf("megalobizSongTitle(%q,%q,%q,%q) = %q,%q 期望 %q,%q", c.raw, c.artist, c.local, c.localArtist, title, artist, c.wantTitle, c.wantArtist)
		}
	}
}

// ⑪ 搜索没问成(5xx、429)记没问成、这一轮不进缓存;最后一条检索词答了 400 算问成了。
func TestMegalobizSearchFailureCountsAsNotAsked(t *testing.T) {
	for _, c := range []struct {
		status   int
		complete bool
	}{{http.StatusBadGateway, false}, {http.StatusTooManyRequests, false}, {http.StatusBadRequest, true}} {
		resetMegalobizCacheForTest(t)
		f := withKugouFakeReq(t, func(r *http.Request, target string) (int, string) { return c.status, `{"error":"x"}` })
		ctx, sub := withLyricSubFetch(qqRoundCtx())
		resolveMegalobizLyric(ctx, "Artist", "Song", "", 200)
		if sub.complete(ctx) != c.complete {
			t.Errorf("%d:完整=%v,期望 %v(搜了 %d 次)", c.status, sub.complete(ctx), c.complete, f.count(megalobizAPIBase+"/search"))
		}
	}
}
