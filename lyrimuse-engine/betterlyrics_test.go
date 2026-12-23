package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
)

const betterLyricsTestWordTTML = `<tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" itunes:timing="Word" xml:lang="en"><head><metadata><ttm:agent type="person" xml:id="v1"/><iTunesMetadata xmlns="http://music.apple.com/lyric-ttml-internal"><songwriters><songwriter>Writer One</songwriter></songwriters></iTunesMetadata></metadata></head><body dur="9.000"><div begin="1.000" end="9.000"><p begin="1.000" end="3.000" itunes:key="L1" ttm:agent="v1"><span begin="1.000" end="2.000">Hello</span> <span begin="2.000" end="3.000">there</span></p><p begin="4.000" end="6.000" itunes:key="L2" ttm:agent="v1"><span begin="4.000" end="6.000">Second</span></p><p begin="7.000" end="9.000" itunes:key="L3" ttm:agent="v1"><span begin="7.000" end="9.000">Third</span></p></div></body></tt>`

const betterLyricsTestLineTTML = `<tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" itunes:timing="Line" xml:lang="en"><head><metadata></metadata></head><body dur="9.000"><div begin="1.000" end="9.000"><p begin="1.000" end="3.000" itunes:key="L1">Hello there</p><p begin="4.000" end="6.000" itunes:key="L2">Second</p><p begin="7.000" end="9.000" itunes:key="L3">Third</p></div></body></tt>`

const betterLyricsTestTwoLineTTML = `<tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" itunes:timing="Line" xml:lang="en"><head><metadata></metadata></head><body dur="6.000"><div begin="1.000" end="6.000"><p begin="1.000" end="3.000" itunes:key="L1">Hello there</p><p begin="4.000" end="6.000" itunes:key="L2">Second</p></div></body></tt>`

const betterLyricsTestUntimedTTML = `<tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" itunes:timing="None" xml:lang="en"><head><metadata></metadata></head><body><div><p>Hello there</p><p>Second</p><p>Third</p></div></body></tt>`

// betterLyricsTestLRCDialect:同一份 TTML 换成缓存里另一种(`lrc:`)命名。
func betterLyricsTestLRCDialect(ttml string) string {
	return strings.NewReplacer(
		`xmlns:itunes="http://music.apple.com/lyric-ttml-internal"`, `xmlns:lrc="http://lrc.red/lyric-ttml-internal"`,
		`xmlns="http://music.apple.com/lyric-ttml-internal"`, `xmlns="http://lrc.red/lyric-ttml-internal"`,
		"<iTunesMetadata", "<sourceMetadata", "</iTunesMetadata>", "</sourceMetadata>",
		"itunes:", "lrc:",
	).Replace(ttml)
}

func betterLyricsTestBody(ttml string) string {
	return `{"ttml":` + strconvQuoteJSON(ttml) + `}`
}

func strconvQuoteJSON(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch r {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		default:
			b.WriteRune(r)
		}
	}
	b.WriteByte('"')
	return b.String()
}

type betterLyricsFakeAnswer struct {
	status int
	header map[string]string
	body   string
}

// betterLyricsFake 把所有 HTTPS 请求指到本地,按处理函数应答(可带应答头),记下收到的请求。
type betterLyricsFake struct {
	mu   sync.Mutex
	reqs []*http.Request
}

func (f *betterLyricsFake) requests() []*http.Request {
	f.mu.Lock()
	defer f.mu.Unlock()
	return slices.Clone(f.reqs)
}

func withBetterLyricsFake(t *testing.T, handle func(r *http.Request) betterLyricsFakeAnswer) *betterLyricsFake {
	t.Helper()
	resetBetterLyricsForTest(t)
	savedGuard, savedBreaker, savedTransport := sharedHostGuard(), sharedLyricSourceBreaker(), sharedLyricSourceTransport()
	setSharedHostGuard(newHostGuard(time.Now))
	setSharedLyricSourceBreaker(newLyricSourceBreaker(time.Now))
	t.Cleanup(func() {
		setSharedHostGuard(savedGuard)
		setSharedLyricSourceBreaker(savedBreaker)
		setSharedLyricSourceTransport(savedTransport)
	})
	f := &betterLyricsFake{}
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		f.mu.Lock()
		f.reqs = append(f.reqs, r)
		f.mu.Unlock()
		a := handle(r)
		for k, v := range a.header {
			w.Header().Set(k, v)
		}
		w.WriteHeader(a.status)
		_, _ = io.WriteString(w, a.body)
	}))
	t.Cleanup(srv.Close)
	addr := srv.Listener.Addr().String()
	setSharedLyricSourceTransport(&http.Transport{
		DialContext: func(ctx context.Context, network, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, network, addr)
		},
		TLSClientConfig: &tls.Config{InsecureSkipVerify: true},
	})
	return f
}

func resetBetterLyricsForTest(t *testing.T) {
	t.Helper()
	savedCache, savedAnswers, savedAfter := betterLyricsCache, betterLyricsAnswers, betterLyricsAfter
	betterLyricsCache = newLyricResultCache[betterLyricsResult]()
	betterLyricsAnswers = newTTLCache[betterLyricsAnswer](betterLyricsAnswerTTL, betterLyricsAnswerMax)
	betterLyricsSetLastFailure("")
	t.Cleanup(func() {
		betterLyricsCache, betterLyricsAnswers, betterLyricsAfter = savedCache, savedAnswers, savedAfter
		betterLyricsSetLastFailure("")
	})
}

func TestBetterLyricsURL(t *testing.T) {
	got := betterLyricsURL("Rock & Roll", "AC/DC", "Hits - Single", 199.6)
	if !strings.HasPrefix(got, "https://api.betterlyrics.org/getLyrics?") {
		t.Fatalf("只问 /getLyrics: %s", got)
	}
	for _, want := range []string{"s=Rock+%26+Roll", "a=AC%2FDC", "al=Hits+-+Single", "d=200"} {
		if !strings.Contains(got, want) {
			t.Errorf("缺 %s: %s", want, got)
		}
	}
	if got := betterLyricsURL("T", "A", "", 0); strings.Contains(got, "d=") || !strings.Contains(got, "al=") {
		t.Errorf("时长 0 不带 d,专辑空也带 al: %s", got)
	}
}

// 两种命名空间解析结果一样;逐行的有正文没逐字;整份没时间轴的、解不开的都不交。
func TestBetterLyricsParseDialects(t *testing.T) {
	word := betterLyricsParse(betterLyricsTestWordTTML)
	if word.empty() || word.yrc == "" || !isTimedLRC(word.lyrics) || !strings.Contains(word.lyrics, "Hello there") {
		t.Fatalf("逐字 TTML: %+v", word)
	}
	if !slices.Equal(word.songwriters, []string{"Writer One"}) {
		t.Errorf("词曲作者: %v", word.songwriters)
	}
	lrc := betterLyricsTestLRCDialect(betterLyricsTestWordTTML)
	if !strings.Contains(lrc, "lrc:timing") || strings.Contains(lrc, "itunes:") {
		t.Fatalf("夹具没换成 lrc 命名: %s", lrc[:200])
	}
	if got := betterLyricsParse(lrc); got.lyrics != word.lyrics || got.yrc != word.yrc || !slices.Equal(got.songwriters, word.songwriters) {
		t.Errorf("lrc 命名的解析结果应跟 itunes 的一样:\n%+v\n%+v", got, word)
	}
	line := betterLyricsParse(betterLyricsTestLineTTML)
	if line.lyrics == "" || line.yrc != "" || !isTimedLRC(line.lyrics) {
		t.Errorf("逐行 TTML: %+v", line)
	}
	if p, ok := applemusicParseTTML(betterLyricsTestTwoLineTTML); !ok || p.empty() {
		t.Fatalf("两行的夹具应解得开,才测得到「不够算有时间轴」那道闸: %+v", p)
	}
	for name, in := range map[string]string{"没时间轴": betterLyricsTestUntimedTTML, "只有两行": betterLyricsTestTwoLineTTML, "解不开": "<tt><body", "空": ""} {
		if r := betterLyricsParse(in); !r.empty() {
			t.Errorf("%s 不交: %+v", name, r)
		}
	}
}

func TestResolveBetterLyricsEndToEnd(t *testing.T) {
	f := withBetterLyricsFake(t, func(r *http.Request) betterLyricsFakeAnswer {
		return betterLyricsFakeAnswer{http.StatusOK, map[string]string{"X-Cache-Status": "HIT", "X-RateLimit-Remaining": "59"},
			betterLyricsTestBody(betterLyricsTestLRCDialect(betterLyricsTestWordTTML))}
	})
	stats := loadLyricSourceStats(filepath.Join(t.TempDir(), lyricSourceStatsFileName), func() time.Time { return lyricSourceStatsTestToday })
	lyricSourceStatsShared.Store(stats)
	t.Cleanup(func() { lyricSourceStatsShared.Store(nil) })

	ctx, sub := withLyricSubFetch(qqRoundCtx())
	r := betterLyricsLyric(ctx, "Artist", "Song", "Album", 200.4)
	if r.yrc == "" || !strings.Contains(r.lyrics, "Hello there") {
		t.Fatalf("命中应交出逐字: %+v", r)
	}
	if !sub.complete(ctx) {
		t.Errorf("问成了应算完整")
	}
	reqs := f.requests()
	if len(reqs) != 1 {
		t.Fatalf("一首歌一次请求: %d", len(reqs))
	}
	req := reqs[0]
	q := req.URL.Query()
	if req.Method != http.MethodGet || req.URL.Path != "/getLyrics" || q.Get("s") != "Song" || q.Get("a") != "Artist" || q.Get("al") != "Album" || q.Get("d") != "200" {
		t.Errorf("请求: %s %s", req.Method, req.URL)
	}
	if q.Has("videoId") || req.Header.Get("X-API-Key") != "" || req.Header.Get("Authorization") != "" {
		t.Errorf("不带 key、不带 videoId: %s %v", req.URL, req.Header)
	}
	if ua := req.Header.Get("User-Agent"); !strings.HasPrefix(ua, clientName+"/") || !strings.Contains(ua, "https://github.com/Yudaotor/lyrimuse") {
		t.Errorf("User-Agent 写明 App 名和联系网址: %q", ua)
	}
	betterLyricsLyric(ctx, "Artist", "Song", "Album", 200.4)
	if n := len(f.requests()); n != 1 {
		t.Errorf("取到的进进程内缓存,不重发: %d", n)
	}
	stats.mu.Lock()
	hits := stats.today().counts(lyricSourceBetterLyrics).CacheStatus["HIT"]
	stats.mu.Unlock()
	if hits != 1 {
		t.Errorf("X-Cache-Status 记进统计: %d", hits)
	}
}

// 401 / 404 / 422 都是答了没有:存进答复缓存、不记没问成;专辑带「 - Single」「 - EP」时去掉后缀再问一次,不带的只问一次。
func TestBetterLyricsAnsweredNoneAndSingleFallback(t *testing.T) {
	for _, status := range []int{http.StatusUnauthorized, http.StatusNotFound, http.StatusUnprocessableEntity} {
		f := withBetterLyricsFake(t, func(r *http.Request) betterLyricsFakeAnswer {
			return betterLyricsFakeAnswer{status, map[string]string{"X-Cache-Status": "MISS"}, `{"error":"x"}`}
		})
		ctx, sub := withLyricSubFetch(qqRoundCtx())
		if r := resolveBetterLyrics(ctx, "Artist", "Song", "Song - Single", 200); !r.empty() {
			t.Fatalf("%d 不该有结果: %+v", status, r)
		}
		reqs := f.requests()
		if len(reqs) != 2 || reqs[0].URL.Query().Get("al") != "Song - Single" || reqs[1].URL.Query().Get("al") != "Song" {
			t.Fatalf("%d: 带后缀的没有,去掉后缀再问一次: %v", status, reqs)
		}
		if !sub.complete(ctx) {
			t.Errorf("%d 是答了没有,不算没问成", status)
		}
		betterLyricsLyric(qqRoundCtx(), "Artist", "Song", "Song - Single", 200)
		if n := len(f.requests()); n != 2 {
			t.Errorf("%d: 答了没有的存下,同一地址不重发: %d", status, n)
		}
		if _, cooling := sharedLyricSourceBreaker().coolingDown(lyricSourceBetterLyrics); cooling {
			t.Errorf("%d 不算这个源坏了", status)
		}
	}

	f := withBetterLyricsFake(t, func(r *http.Request) betterLyricsFakeAnswer {
		if r.URL.Query().Get("al") == "Hits" {
			return betterLyricsFakeAnswer{http.StatusOK, nil, betterLyricsTestBody(betterLyricsTestLineTTML)}
		}
		return betterLyricsFakeAnswer{http.StatusUnauthorized, nil, ""}
	})
	if r := betterLyricsLyric(qqRoundCtx(), "Artist", "Song", "Hits - EP", 200); r.lyrics == "" {
		t.Errorf("去掉「 - EP」后命中: %v", f.requests())
	}
	f = withBetterLyricsFake(t, func(r *http.Request) betterLyricsFakeAnswer {
		return betterLyricsFakeAnswer{http.StatusUnauthorized, nil, ""}
	})
	betterLyricsLyric(qqRoundCtx(), "Artist", "Song", "Hits", 200)
	if n := len(f.requests()); n != 1 {
		t.Errorf("专辑没有后缀只问一次: %d", n)
	}
	if r := betterLyricsLyric(qqRoundCtx(), "", "Song", "Hits", 200); !r.empty() || len(f.requests()) != 1 {
		t.Errorf("没有歌手不发请求")
	}
}

// 5xx 没问成:不再问去掉后缀那条、记没问成、不存答复,下次照样问。
func TestBetterLyricsServerErrorNotCached(t *testing.T) {
	f := withBetterLyricsFake(t, func(r *http.Request) betterLyricsFakeAnswer {
		return betterLyricsFakeAnswer{http.StatusBadGateway, nil, ""}
	})
	ctx, sub := withLyricSubFetch(qqRoundCtx())
	resolveBetterLyrics(ctx, "Artist", "Song", "Song - Single", 200)
	if n := len(f.requests()); n != 1 {
		t.Errorf("没问成不再问第二条: %d", n)
	}
	if sub.complete(ctx) {
		t.Errorf("5xx 应记没问成")
	}
	if r := betterLyricsLyric(qqRoundCtx(), "Artist", "Song", "Song - Single", 200); !r.empty() {
		t.Errorf("5xx 不该有结果: %+v", r)
	}
	if n := len(f.requests()); n != 2 {
		t.Errorf("没问成的不存: %d", n)
	}
}

// 429:前台给了短的 Retry-After 等一下重发一次;后台不重发、停后台请求;长的 Retry-After 让这个源进冷却。都不存答复。
func TestBetterLyricsRateLimited(t *testing.T) {
	var waited []time.Duration
	first := true
	f := withBetterLyricsFake(t, func(r *http.Request) betterLyricsFakeAnswer {
		if first {
			first = false
			return betterLyricsFakeAnswer{http.StatusTooManyRequests, map[string]string{"Retry-After": "1", "X-RateLimit-Remaining": "0"}, ""}
		}
		return betterLyricsFakeAnswer{http.StatusOK, nil, betterLyricsTestBody(betterLyricsTestWordTTML)}
	})
	betterLyricsAfter = func(d time.Duration) <-chan time.Time {
		waited = append(waited, d)
		c := make(chan time.Time, 1)
		c <- time.Time{}
		return c
	}
	if r := betterLyricsLyric(qqRoundCtx(), "Artist", "Song", "Album", 200); r.yrc == "" {
		t.Fatalf("前台短限流等一下重发后命中: %+v", r)
	}
	if n := len(f.requests()); n != 2 || !slices.Equal(waited, []time.Duration{time.Second}) {
		t.Errorf("前台按 Retry-After 等一次、重发一次: 请求 %d 次,等 %v", n, waited)
	}

	f = withBetterLyricsFake(t, func(r *http.Request) betterLyricsFakeAnswer {
		return betterLyricsFakeAnswer{http.StatusTooManyRequests, map[string]string{"Retry-After": "1"}, ""}
	})
	bg, _ := withLyricSourceRound(withBackgroundOutbound(withPlayerQueueTrack(context.Background())))
	betterLyricsLyric(bg, "Artist", "Song", "Album", 200)
	if n := len(f.requests()); n != 1 || len(waited) != 1 {
		t.Errorf("后台不等、不重发: 请求 %d 次,等 %v", n, waited)
	}
	if _, paused := sharedHostGuard().backgroundPausedUntil("api.betterlyrics.org"); !paused {
		t.Errorf("后台 429 后停后台请求")
	}
	if betterLyricsAnswers.len() != 0 {
		t.Errorf("429 没问成,不存答复")
	}

	f = withBetterLyricsFake(t, func(r *http.Request) betterLyricsFakeAnswer {
		return betterLyricsFakeAnswer{http.StatusTooManyRequests, map[string]string{"Retry-After": "120"}, ""}
	})
	betterLyricsLyric(qqRoundCtx(), "Artist", "Song", "Album", 200)
	if n := len(f.requests()); n != 1 || len(waited) != 1 {
		t.Errorf("长 Retry-After 不等、不重发: 请求 %d 次,等 %v", n, waited)
	}
	if _, cooling := sharedLyricSourceBreaker().coolingDown(lyricSourceBetterLyrics); !cooling {
		t.Errorf("前台长限流后这个源进冷却")
	}
}

// 应答头报剩余次数到 0(还没被拒)先停后台请求;还有余量不停。
func TestBetterLyricsRemainingZeroPausesBackground(t *testing.T) {
	remaining := ""
	withBetterLyricsFake(t, func(r *http.Request) betterLyricsFakeAnswer {
		h := map[string]string{"X-RateLimit-Limit": "15"}
		if remaining != "" {
			h["X-RateLimit-Remaining"] = remaining
		}
		return betterLyricsFakeAnswer{http.StatusUnauthorized, h, ""}
	})
	for _, r := range []string{"", "3"} {
		remaining = r
		betterLyricsLyric(qqRoundCtx(), "Artist", "Song "+r, "Album", 200)
		if _, paused := sharedHostGuard().backgroundPausedUntil("api.betterlyrics.org"); paused {
			t.Errorf("剩余次数 %q 不停", r)
		}
	}
	remaining = "0"
	betterLyricsLyric(qqRoundCtx(), "Artist", "Song B", "Album", 200)
	if _, paused := sharedHostGuard().backgroundPausedUntil("api.betterlyrics.org"); !paused {
		t.Errorf("剩余 0 停后台请求")
	}
}

// 403 / 网页 / 空应答体是被拒,200 却没有 ttml 是接口变了;之后任何一次正常答了(含答了没有)就清掉。
func TestBetterLyricsFailureReasons(t *testing.T) {
	answer := betterLyricsFakeAnswer{http.StatusForbidden, nil, ""}
	withBetterLyricsFake(t, func(r *http.Request) betterLyricsFakeAnswer { return answer })
	ask := func(title string) string {
		betterLyricsLyric(qqRoundCtx(), "Artist", title, "Album", 200)
		return betterLyricsLastFailureNow()
	}
	if got := ask("A"); got != lyricFailureReasonBetterLyricsRejected {
		t.Errorf("403: %q", got)
	}
	answer = betterLyricsFakeAnswer{http.StatusUnauthorized, nil, ""}
	if got := ask("B"); got != "" {
		t.Errorf("答了没有就清掉: %q", got)
	}
	answer = betterLyricsFakeAnswer{http.StatusOK, nil, "<!DOCTYPE html><html></html>"}
	if got := ask("C"); got != lyricFailureReasonBetterLyricsRejected {
		t.Errorf("200 网页: %q", got)
	}
	answer = betterLyricsFakeAnswer{http.StatusOK, nil, `{"lyrics":"x"}`}
	if got := ask("D"); got != lyricFailureReasonBetterLyricsEndpointChanged {
		t.Errorf("200 没有 ttml: %q", got)
	}
	answer = betterLyricsFakeAnswer{http.StatusOK, nil, ""}
	if got := ask("E"); got != lyricFailureReasonBetterLyricsRejected {
		t.Errorf("200 空应答体: %q", got)
	}
	answer = betterLyricsFakeAnswer{http.StatusOK, nil, betterLyricsTestBody(betterLyricsTestWordTTML)}
	if got := ask("F"); got != "" {
		t.Errorf("命中就清掉: %q", got)
	}
}

// 取到的词进结果缓存(lyricResultCacheTTL),答复缓存过期后也不重发;答了没有的只存在答复缓存里,过了 betterLyricsAnswerTTL 再问。
func TestBetterLyricsCacheLifetimes(t *testing.T) {
	now := withTTLCacheClock(t)
	hit := true
	f := withBetterLyricsFake(t, func(r *http.Request) betterLyricsFakeAnswer {
		if hit && r.URL.Query().Get("s") == "Hit" {
			return betterLyricsFakeAnswer{http.StatusOK, nil, betterLyricsTestBody(betterLyricsTestWordTTML)}
		}
		return betterLyricsFakeAnswer{http.StatusUnauthorized, nil, ""}
	})
	betterLyricsLyric(qqRoundCtx(), "Artist", "Hit", "Album", 200)
	betterLyricsLyric(qqRoundCtx(), "Artist", "Miss", "Album", 200)
	if n := len(f.requests()); n != 2 {
		t.Fatalf("各问一次: %d", n)
	}
	*now = now.Add(betterLyricsAnswerTTL + time.Minute)
	hit = false
	if r := betterLyricsLyric(qqRoundCtx(), "Artist", "Hit", "Album", 200); r.yrc == "" {
		t.Errorf("取到的词在结果缓存里还在: %+v", r)
	}
	betterLyricsLyric(qqRoundCtx(), "Artist", "Miss", "Album", 200)
	reqs := f.requests()
	if len(reqs) != 3 || reqs[2].URL.Query().Get("s") != "Miss" {
		t.Errorf("只重问答了没有的那首: %d 次", len(reqs))
	}
}

func TestBetterLyricsQueries(t *testing.T) {
	type q = betterLyricsQuery
	for _, c := range []struct {
		name                 string
		artist, title, album string
		dur                  float64
		want                 []q
	}{
		{"没什么可清理的只问一次", "Prince", "Kiss", "Parade", 200, []q{{"Prince", "Kiss", "Parade"}}},
		{"单曲后缀", "Prince", "Kiss", "Kiss - Single", 200, []q{{"Prince", "Kiss", "Kiss - Single"}, {"Prince", "Kiss", "Kiss"}}},
		{"合作歌手只留第一位", "Prince & The Revolution", "Take Me With U", "Purple Rain", 200,
			[]q{{"Prince & The Revolution", "Take Me With U", "Purple Rain"}, {"Prince", "Take Me With U", "Purple Rain"}}},
		{"歌名、专辑的括号和后缀一起清理,最多三种", "fun.", "Some Nights (feat. X)", "Some Nights (Deluxe) - EP", 200,
			[]q{{"fun.", "Some Nights (feat. X)", "Some Nights (Deluxe) - EP"}, {"fun.", "Some Nights (feat. X)", "Some Nights (Deluxe)"}, {"fun.", "Some Nights", "Some Nights"}}},
		{"歌名写着另一版的不清理", "Prince & The Revolution", "Kiss (Live)", "Parade", 200, []q{{"Prince & The Revolution", "Kiss (Live)", "Parade"}}},
		{"专辑写着另一版的不清理", "Prince & The Revolution", "Kiss", "Parade (Live)", 200, []q{{"Prince & The Revolution", "Kiss", "Parade (Live)"}}},
		{"时长不知道的不清理", "Prince & The Revolution", "Kiss", "Parade (Deluxe)", 0, []q{{"Prince & The Revolution", "Kiss", "Parade (Deluxe)"}}},
		{"括号里是分部编号的不去掉", "Prince", "Kiss (Part 2)", "Parade (Deluxe)", 200, []q{{"Prince", "Kiss (Part 2)", "Parade (Deluxe)"}}},
		{"整个歌名都在括号里,照原样", "Prince", "(Untitled)", "[X]", 200, []q{{"Prince", "(Untitled)", "[X]"}}},
	} {
		if got := betterLyricsQueries(c.artist, c.title, c.album, c.dur); !slices.Equal(got, c.want) {
			t.Errorf("%s: %q,要 %q", c.name, got, c.want)
		}
	}
}

// 原样没命中、清理过的写法命中;命中之后不再往下问。
func TestResolveBetterLyricsCleanedForm(t *testing.T) {
	f := withBetterLyricsFake(t, func(r *http.Request) betterLyricsFakeAnswer {
		if q := r.URL.Query(); q.Get("a") == "Prince" && q.Get("s") == "Take Me With U" && q.Get("al") == "Purple Rain" {
			return betterLyricsFakeAnswer{http.StatusOK, nil, betterLyricsTestBody(betterLyricsTestLineTTML)}
		}
		return betterLyricsFakeAnswer{http.StatusUnauthorized, map[string]string{"X-Cache-Status": "MISS"}, ""}
	})
	if r := betterLyricsLyric(qqRoundCtx(), "Prince & The Revolution", "Take Me With U", "Purple Rain (Deluxe)", 234); r.lyrics == "" || len(f.requests()) != 2 {
		t.Errorf("清理过的写法该命中: %+v,请求 %d 次", r, len(f.requests()))
	}
	if r := betterLyricsLyric(qqRoundCtx(), "Prince", "Take Me With U", "Purple Rain", 234); r.lyrics == "" || len(f.requests()) != 2 {
		t.Errorf("同一地址用存下的答复: 请求 %d 次", len(f.requests()))
	}
}

// 401 带 MISS 是「没缓存」,日志不记 WARN、汇总计 notfound;不带的 401(收紧了不带 key 的访问)和别家的 401 照旧记失败。
func TestBetterLyricsNotCachedIsNotLoggedAsFailure(t *testing.T) {
	header := map[string]string{"X-Cache-Status": "MISS"}
	withBetterLyricsFake(t, func(r *http.Request) betterLyricsFakeAnswer {
		return betterLyricsFakeAnswer{http.StatusUnauthorized, header, ""}
	})
	var buf bytes.Buffer
	prev := slog.Default()
	slog.SetDefault(slog.New(slog.NewTextHandler(&buf, &slog.HandlerOptions{Level: slog.LevelInfo})))
	t.Cleanup(func() { slog.SetDefault(prev) })
	ask := func(u string) string {
		buf.Reset()
		req, _ := http.NewRequestWithContext(qqRoundCtx(), http.MethodGet, u, nil)
		resp, err := doHTTPTracked(lyricHTTPClient(time.Second), req)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		return buf.String()
	}
	if out := ask(betterLyricsAPIBase + "/getLyrics?s=1"); strings.Contains(out, "WARN") {
		t.Errorf("没缓存不该记 WARN: %s", out)
	}
	if out := ask("https://lrclib.net/api/get?x=1"); !strings.Contains(out, "WARN") {
		t.Errorf("别家的 401 照旧记: %q", out)
	}
	header = nil
	if out := ask(betterLyricsAPIBase + "/getLyrics?s=2"); !strings.Contains(out, "WARN") {
		t.Errorf("不带 MISS 的 401 照旧记: %q", out)
	}
}
