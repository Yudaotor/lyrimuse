package main

import (
	"context"
	"encoding/json"
	"os"
	"strings"
	"testing"
	"time"
)

const holdTestBrowser = "company.thebrowser.Browser"

// webSpotifyTick:浏览器里 Spotify 网页版在放的一拍;undecided = App 还没认出是歌还是单集。
func webSpotifyTick(artist, title, album string, pos float64, at time.Time, undecided bool) snapshot {
	return snapshot{Title: title, Artist: artist, Album: album, Bundle: holdTestBrowser, Duration: 240,
		Playing: true, Rate: 1, Position: pos, AnchorTS: at, SpokenPending: undecided}
}

// webEpisodeTick:认出来之后的单集:歌手换成节目名、专辑清空。
func webEpisodeTick(show, title string, pos float64, at time.Time) snapshot {
	s := webSpotifyTick(show, title, "", pos, at, false)
	s.Spoken = true
	return s
}

// startHeldRound 起一轮替身解析:跟 trackEnrichment 起首次解析时一样绑上扣押,搜到词之后走写缓存那道闸。
// 返回这一轮的 ctx 和「写没写进去」。
func startHeldRound(t *testing.T, key string) (context.Context, <-chan bool) {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	enrichMu.Lock()
	ctx = withEnrichHoldLocked(ctx, key, cancel)
	enrichMu.Unlock()
	wrote := make(chan bool, 1)
	go func() {
		ok := enrichHoldAllows(ctx)
		if ok {
			commitEnrichEntry(key, enrichEntry{TS: time.Now().Unix(), Lyrics: bt("[00:01.00]歌词")})
		}
		wrote <- ok
	}()
	return ctx, wrote
}

func heldRoundFixture(t *testing.T, tracks ...snapshot) *poller {
	t.Helper()
	resetEnrichRetracted(t)
	withLyricsDir(t)
	withEnrichCache(t, nil)
	t.Cleanup(func() {
		enrichMu.Lock()
		settleEnrichHoldLocked(enrichHeld, true)
		enrichMu.Unlock()
	})
	return handleTestPoller(t, tracks...)
}

func cachedForTest(key string) bool {
	enrichMu.Lock()
	defer enrichMu.Unlock()
	_, ok := enrichCache[key]
	return ok
}

func stillHeld(t *testing.T, wrote <-chan bool, when string) {
	t.Helper()
	select {
	case ok := <-wrote:
		t.Fatalf("%s:这一轮该还扣着,却已经有了结果 wrote=%v", when, ok)
	default:
	}
}

func TestAppStateSnapshotCarriesSpokenPending(t *testing.T) {
	parse := func(player, track string) snapshot {
		var rec appStateRecord
		raw := `{"player":"` + player + `","state":"playing","track":{"play_seq":1,"title":"a","artist":"b","album":"c"` + track + `}}`
		if err := json.Unmarshal([]byte(raw), &rec); err != nil {
			t.Fatal(err)
		}
		return appStateSnapshot(rec, time.Now())
	}
	if s := parse(holdTestBrowser, `,"spoken_pending":true`); !s.SpokenPending || !s.episodeUndecided() || s.spotifyEpisode() {
		t.Fatalf("网页版还没认出来: %+v", s)
	}
	if s := parse(holdTestBrowser, ``); s.SpokenPending || s.episodeUndecided() {
		t.Fatalf("没有这个键 = 不用等: %+v", s)
	}
	if s := parse(holdTestBrowser, `,"spoken":true`); !s.spotifyEpisode() {
		t.Fatalf("浏览器里的有声内容是 Spotify 单集: %+v", s)
	}
	if s := parse(qqMusicBundleID, ``); !s.SpokenPending || s.episodeUndecided() {
		t.Fatalf("QQ 还在判时照常存字幕,不扣: %+v", s)
	}
	if s := parse(qqMusicBundleID, `,"spoken":true`); s.spotifyEpisode() {
		t.Fatalf("QQ 的有声节目要搜字幕,不当 Spotify 单集: %+v", s)
	}
}

// 没结论时是歌:换到的那一拍就开会话、起解析,结果扣着;App 撤掉标记的那一拍放行写进缓存,正在播放和预取也不再等。
func TestUndecidedSongCommitsOnVerdict(t *testing.T) {
	at := handleClock()
	a := webSpotifyTick("周杰伦", "晴天", "叶惠美", 0, at(0), true)
	key := enrichKey(a.Artist, a.Title, a.Album)
	p := heldRoundFixture(t, a)
	handleTick(p, at(0), a)
	if p.sess == nil || p.sess.enrichHold == nil || !p.sess.prefetchDeferred || !p.sess.pnPending {
		t.Fatalf("第一拍就开会话、扣住写缓存: %+v", p.sess)
	}
	_, wrote := startHeldRound(t, key)
	handleTick(p, at(1), webSpotifyTick("周杰伦", "晴天", "叶惠美", 1, at(1), true))
	stillHeld(t, wrote, "还没结论")
	if cachedForTest(key) {
		t.Fatal("还没结论不该写进缓存")
	}
	handleTick(p, at(2), webSpotifyTick("周杰伦", "晴天", "叶惠美", 2, at(2), false))
	if !<-wrote || !cachedForTest(key) {
		t.Fatal("是歌:扣着的这一轮该写进缓存")
	}
	if p.sess.enrichHold != nil || p.sess.prefetchDeferred || p.sess.isSpoken {
		t.Fatalf("是歌:不再等: %+v", p.sess)
	}
}

// 没结论时是单集:扣着的一轮取消、不写缓存,认出来的单集自己也不起解析、不写缓存、不报正在播放。
func TestUndecidedEpisodeLeavesNoCacheEntry(t *testing.T) {
	at := handleClock()
	a := webSpotifyTick("NPR", "Morning News", "Up First from NPR", 0, at(0), true)
	b := webEpisodeTick("Up First from NPR", "Morning News", 1, at(1))
	oldKey, newKey := enrichKey(a.Artist, a.Title, a.Album), enrichKey(b.Artist, b.Title, b.Album)
	p := heldRoundFixture(t, a)
	handleTick(p, at(0), a)
	ctx, wrote := startHeldRound(t, oldKey)
	handleTick(p, at(1), b)
	if <-wrote || ctx.Err() == nil {
		t.Fatalf("是单集:这一轮该取消、不写缓存 ctx=%v", ctx.Err())
	}
	commitEnrichEntry(oldKey, enrichEntry{TS: time.Now().Unix(), Lyrics: bt("[00:01.00]歌词")})
	for s := 2; s <= 200; s += 11 {
		handleTick(p, at(s), webEpisodeTick("Up First from NPR", "Morning News", float64(s), at(s)))
	}
	enrichMu.Lock()
	inflight, entries := enrichInflight[newKey], len(enrichCache)
	enrichMu.Unlock()
	if inflight || entries != 0 {
		t.Fatalf("单集不搜词、不留条目: inflight=%v entries=%d", inflight, entries)
	}
	if !p.sess.isSpoken || p.sess.announcing || !p.sess.listenSent || len(p.submitsInflight) != 0 {
		t.Fatalf("单集不当歌: %+v", p.sess)
	}
}

// 一直没结论:等到上限当歌放行。之后才认出是单集的,这期间写下的条目撤回;开播前就在的条目不动。
func TestUndecidedReleasesAtLimitAndLateEpisodeRetracts(t *testing.T) {
	at := handleClock()
	a := webSpotifyTick("NPR", "Morning News", "Up First from NPR", 0, at(0), true)
	key := enrichKey(a.Artist, a.Title, a.Album)
	p := heldRoundFixture(t, a)
	handleTick(p, at(0), a)
	_, wrote := startHeldRound(t, key)
	limit := int(spokenVerdictWait / time.Second)
	handleTick(p, at(limit-1), webSpotifyTick(a.Artist, a.Title, a.Album, 3, at(limit-1), true))
	stillHeld(t, wrote, "上限之内")
	handleTick(p, at(limit), webSpotifyTick(a.Artist, a.Title, a.Album, 4, at(limit), true))
	if !<-wrote || !cachedForTest(key) {
		t.Fatal("等到上限:当歌写进缓存")
	}
	older := enrichKey("别人", "别的歌", "")
	enrichMu.Lock()
	enrichCache[older] = enrichEntry{TS: at(0).Add(-time.Hour).Unix()}
	enrichMu.Unlock()
	handleTick(p, at(limit+2), webEpisodeTick("Up First from NPR", "Morning News", 6, at(limit+2)))
	if cachedForTest(key) || !cachedForTest(older) {
		t.Fatalf("晚到的单集结论:只撤这次写下的 key=%v older=%v", cachedForTest(key), cachedForTest(older))
	}
}

// 没结论时又换了一首:上一轮丢掉,新的一首自己扣、自己放行;换回来重新起的一轮照常写。
func TestUndecidedThenAnotherTrack(t *testing.T) {
	at := handleClock()
	a := webSpotifyTick("周杰伦", "晴天", "叶惠美", 0, at(0), true)
	b := webSpotifyTick("周杰伦", "东风破", "叶惠美", 0, at(1), true)
	ka, kb := enrichKey(a.Artist, a.Title, a.Album), enrichKey(b.Artist, b.Title, b.Album)
	p := heldRoundFixture(t, a, b)
	handleTick(p, at(0), a)
	ctxA, wroteA := startHeldRound(t, ka)
	handleTick(p, at(1), b)
	_, wroteB := startHeldRound(t, kb)
	if <-wroteA || ctxA.Err() == nil {
		t.Fatal("没结论就换走:上一轮丢掉")
	}
	stillHeld(t, wroteB, "新的一首自己等")
	handleTick(p, at(2), webSpotifyTick(b.Artist, b.Title, b.Album, 1, at(2), false))
	if !<-wroteB || cachedForTest(ka) || !cachedForTest(kb) {
		t.Fatalf("只写新的一首: a=%v b=%v", cachedForTest(ka), cachedForTest(kb))
	}
	handleTick(p, at(3), webSpotifyTick(a.Artist, a.Title, a.Album, 0, at(3), false))
	_, again := startHeldRound(t, ka)
	if !<-again || !cachedForTest(ka) {
		t.Fatal("换回来、已有结论:照常写")
	}
}

// 停播、退出时没结论的那一轮也要了结,别把它的 goroutine 挂在那里。
func TestUndecidedThenStopped(t *testing.T) {
	at := handleClock()
	a := webSpotifyTick("周杰伦", "晴天", "叶惠美", 0, at(0), true)
	p := heldRoundFixture(t, a)
	handleTick(p, at(0), a)
	_, wrote := startHeldRound(t, enrichKey(a.Artist, a.Title, a.Album))
	handleTick(p, at(1), snapshot{})
	if <-wrote {
		t.Fatal("没结论就停了:不写")
	}
}

// 换歌提交上一首、别的歌的补全都会起解析:扣押只绑正在播的这首(含它的时长变体)。
func TestEnrichHoldBindsOnlyThePlayingKey(t *testing.T) {
	h := holdEnrichCommits("a|t|b")
	defer settleEnrichHold(h, true)
	bound := func(key string) bool {
		enrichMu.Lock()
		defer enrichMu.Unlock()
		return withEnrichHoldLocked(context.Background(), key, func() {}).Value(enrichHoldCtxKey{}) != nil
	}
	if !bound("a|t|b") || !bound("a|t~dur200|b") || bound("a|t2|b") {
		t.Fatalf("base=%v variant=%v other=%v", bound("a|t|b"), bound("a|t~dur200|b"), bound("a|t2|b"))
	}
}

// 首次解析的每次写缓存都要过扣押那道闸,起解析时要绑上扣押。
func TestResolveEnrichCommitsGoThroughHold(t *testing.T) {
	raw, err := os.ReadFile("enrich.go")
	if err != nil {
		t.Fatal(err)
	}
	src := string(raw)
	_, body, ok := strings.Cut(src, "\nfunc resolveEnrichAsync(")
	if !ok {
		t.Fatal("找不到 resolveEnrichAsync")
	}
	body, _, _ = strings.Cut(body, "\n}\n")
	if n := strings.Count(body, "commitEnrichEntry"); n != 1 || !containsCode(body, "if enrichHoldAllows(ctx) { commitEnrichEntrySince(key, e, stamp) }") {
		t.Fatalf("resolveEnrichAsync 里写缓存只该走 commit 那一处,现在 %d 处", n)
	}
	if !containsCode(src, "cancelCtx = withEnrichHoldLocked(cancelCtx, playKey, cancel)") {
		t.Fatal("起首次解析时要绑上扣押")
	}
}
