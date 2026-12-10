package main

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"reflect"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// ListenBrainz 的歌手、歌名、专辑写法跟 Last.fm 共用一套(applyMatchRule / matchAlbumTag / 同一份编目判定),见 12 章决策 165。

// seededCatalog:缓存里只有这一条结论(作用域「智能」)的匹配器;联网就算失败(假服务器对没预设的请求报错)。
func seededCatalog(t *testing.T, key string, d lastfmCatalogDecision) *lastfmCatalogMatcher {
	t.Helper()
	col, _ := newCatalogServer(t, map[string]probeResp{})
	d.TS, d.V, d.Ext, d.Tail = time.Now().Unix(), lastfmCatalogDecisionVersion, lastfmCatalogExtVersion, lastfmCatalogTailVersion
	if d.Scope == "" {
		d.Scope = scopeAll.id()
	}
	col.cache[key] = d
	return col
}

// parityResponses:三首歌。陶喆那首编目里有繁体条目(match);方大同合唱那首原样就是编目条目(keep,仅第一位也不截);
// A & B 那首编目里没有(defer,仅第一位时截成 A)。
func parityResponses() map[string]probeResp {
	return map[string]probeResp{
		infoKey("陶喆, 卢广仲", "那个女孩"):                      {body: notFoundJSON},
		infoKey("陶喆", "那个女孩"):                           {body: trackJSON("", 126, 0)},
		infoKey("卢广仲", "那个女孩"):                          {body: notFoundJSON},
		topKey("陶喆"):                                    {body: topTracksJSON("陶喆", "那個女孩", 889)},
		infoKey("陶喆", "那個女孩"):                           {body: trackJSON("", 889, 267000)},
		infoKey("Khalil Fong & Fiona Sit", "Love Song"): {body: trackJSON("mb-love", 30000, 200000)},
		infoKey("A & B", "无收录"):                         {body: notFoundJSON},
		infoKey("A", "无收录"):                             {body: notFoundJSON},
		infoKey("B", "无收录"):                             {body: notFoundJSON},
	}
}

type paritySong struct {
	artist, track, album string
	dur                  float64
}

var paritySongs = []paritySong{
	{"陶喆, 卢广仲", "那个女孩", "那个女孩 - Single", 267.333},
	{"Khalil Fong & Fiona Sit", "Love Song", "Love Song - EP", 200},
	{"A & B", "无收录", "碟", 180},
}

// 三档 × 自定义的歌名(匹配条目 / 原始)× 歌手(匹配条目 / 仅第一位 / 原始):同一首歌、同一份编目应答,ListenBrainz 交出去的
// 歌手、歌名、专辑跟 Last.fm 逐字一样。两边各用一个新匹配器,ListenBrainz 自己判,不是读 Last.fm 判好的缓存。
func TestLBWriteMatchesLastfmForSameInput(t *testing.T) {
	type rule struct {
		name                      string
		mode                      string
		artist, track, firstOnly  bool
		wantTaoArtist, wantTaoTrk string
	}
	rules := []rule{
		{"智能", lastfmMatchSmart, true, true, false, "陶喆", "那個女孩"},
		{"原始", lastfmMatchRaw, false, false, false, "陶喆, 卢广仲", "那个女孩"},
		{"自定义 歌名匹配 歌手匹配", lastfmMatchCustom, true, true, false, "陶喆", "那個女孩"},
		{"自定义 歌名匹配 歌手仅第一位", lastfmMatchCustom, false, true, true, "陶喆", "那个女孩"},
		{"自定义 歌名匹配 歌手原始", lastfmMatchCustom, false, true, false, "陶喆, 卢广仲", "那个女孩"},
		// 编目判同一首时繁简算同一个歌名,候选的歌名写法跟着歌手一起来,Last.fm 那边同样如此。
		{"自定义 歌名原始 歌手匹配", lastfmMatchCustom, true, false, false, "陶喆", "那個女孩"},
		{"自定义 歌名原始 歌手仅第一位", lastfmMatchCustom, false, false, true, "陶喆", "那个女孩"},
		{"自定义 歌名原始 歌手原始", lastfmMatchCustom, false, false, false, "陶喆, 卢广仲", "那个女孩"},
	}
	for _, r := range rules {
		t.Run(r.name, func(t *testing.T) {
			resetLBLookupForTest(t)
			lfmCol, _ := newCatalogServer(t, parityResponses())
			lbCol, _ := newCatalogServer(t, parityResponses())
			setMatch(t, r.mode, r.artist, r.track, r.firstOnly)
			if r.mode == lastfmMatchCustom {
				withLBCustom(t, r.artist, r.track, r.firstOnly)
			} else {
				withLBWriteMode(t, r.mode)
			}
			withLBCatalog(t, lbCol)
			for i, s := range paritySongs {
				la, lt := resolveScrobbleTags(context.Background(), lfmCol, s.artist, s.track, s.dur)
				lal := lastfmAlbumTag(s.album)
				meta := lbTrackMeta{ArtistName: s.artist, TrackName: s.track, ReleaseName: s.album,
					AdditionalInfo: map[string]any{"duration_ms": int64(s.dur * 1000)}}
				prefetchLBCatalog(context.Background(), meta)
				got := applyLBWriteMode(meta)
				if got.ArtistName != la || got.TrackName != lt || got.ReleaseName != lal {
					t.Errorf("%s / %s:ListenBrainz %q / %q / %q,Last.fm %q / %q / %q", s.artist, s.track,
						got.ArtistName, got.TrackName, got.ReleaseName, la, lt, lal)
				}
				if i == 0 && (got.ArtistName != r.wantTaoArtist || got.TrackName != r.wantTaoTrk) {
					t.Errorf("陶喆那首该发 %q / %q,got %q / %q", r.wantTaoArtist, r.wantTaoTrk, got.ArtistName, got.TrackName)
				}
			}
		})
	}
}

// 按编目改了歌手或歌名之后,按原样查到的 MusicBrainz 录音还得跟改写后的写法对得上才附 MBID;对不上一个都不附。
func TestLBWriteDropsMBIDsThatDisagreeWithRewrite(t *testing.T) {
	f := &fakeLBLookup{answer: eason}
	c := newWriteModeClient(t, f)
	withLBWriteMode(t, lastfmMatchSmart)
	for _, tc := range []struct {
		name                string
		artist, track       string
		wantMBID            bool
		wantArtist, wantTrk string
	}{
		{"改写成繁体,录音对得上", "陳奕迅", "浮誇", true, "陳奕迅", "浮誇"},
		{"改写后歌手、歌名都跟录音对不上", "Some Other Band", "Exaggerated Remix", false, "Some Other Band", "Exaggerated Remix"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			withLBCatalog(t, seededCatalog(t, "陈奕迅\n浮夸", lastfmCatalogDecision{Verdict: verdictMatch, Artist: tc.artist, Track: tc.track}))
			if err := c.submit(context.Background(), "single", 1790000000, easonMeta()); err != nil {
				t.Fatal(err)
			}
			got := f.lastSubmit(t)
			if got.ArtistName != tc.wantArtist || got.TrackName != tc.wantTrk || got.ReleaseName != "U87" {
				t.Fatalf("写法该按编目,got %+v", got)
			}
			has := got.AdditionalInfo["recording_mbid"] != nil || got.AdditionalInfo["artist_mbids"] != nil || got.AdditionalInfo["release_mbid"] != nil
			if has != tc.wantMBID {
				t.Fatalf("附 MBID = %v,want %v:%+v", has, tc.wantMBID, got.AdditionalInfo)
			}
			if tc.wantMBID && (got.AdditionalInfo["recording_mbid"] != "rec-1" || !reflect.DeepEqual(got.AdditionalInfo["artist_mbids"], []any{"a-1"})) {
				t.Fatalf("对得上时照样附:%+v", got.AdditionalInfo)
			}
		})
	}
}

// Last.fm 在用编目、作用域又不同时,ListenBrainz 判出的结论只放进进程内那份,不顶掉盘上 Last.fm 的那条;作用域相同、
// 或 Last.fm 没开时照常写进共用的缓存。
func TestLBCatalogPersistOnlyWhenScopesAgree(t *testing.T) {
	resetLBLookupForTest(t)
	key := "陶喆, 卢广仲\n那个女孩"
	meta := lbTrackMeta{ArtistName: "陶喆, 卢广仲", TrackName: "那个女孩", AdditionalInfo: map[string]any{"duration_ms": int64(267333)}}

	col, _ := newCatalogServer(t, parityResponses())
	withLBCatalog(t, col)
	setMatch(t, lastfmMatchSmart, true, true, false)
	setFeatureForTest(t, func(f *featureFlags) { f.LastfmMirrorScrobble = true })
	withLBCustom(t, false, true, false)
	prefetchLBCatalog(context.Background(), meta)
	if d, ok := col.cache[key]; ok {
		t.Fatalf("作用域不同,不该写进共用缓存:%+v", d)
	}
	if _, ok := col.side[sideKey(key, matchScope{track: true})]; !ok {
		t.Fatal("作用域不同时该记进进程内那份")
	}
	if got := applyLBWriteMode(meta); got.ArtistName != "陶喆, 卢广仲" || got.TrackName != "那个女孩" {
		t.Fatalf("只许改歌名时不采纳换了歌手的候选,got %q / %q", got.ArtistName, got.TrackName)
	}

	col2, _ := newCatalogServer(t, parityResponses())
	withLBCatalog(t, col2)
	withLBWriteMode(t, lastfmMatchSmart)
	prefetchLBCatalog(context.Background(), meta)
	if d := col2.cache[key]; d.Verdict != verdictMatch || d.Scope != "at" {
		t.Fatalf("作用域相同该写进共用缓存,got %+v", d)
	}

	col3, _ := newCatalogServer(t, parityResponses())
	withLBCatalog(t, col3)
	setFeatureForTest(t, func(f *featureFlags) { f.LastfmMirrorScrobble = false })
	withLBCustom(t, false, true, false)
	prefetchLBCatalog(context.Background(), meta)
	if d := col3.cache[key]; d.Scope != "t" {
		t.Fatalf("Last.fm 没开时 ListenBrainz 的结论写进共用缓存,got %+v", d)
	}
}

// 同一首、同一作用域同时判两次(Last.fm 和 ListenBrainz 同一刻交):只联网判一次,后到的读先到的结论。
func TestCatalogResolveJoinsInflightDecision(t *testing.T) {
	stubAliases(t, nil)
	stubCatalogNameSources(t, catalogNameSources{})
	release := make(chan struct{})
	var own atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()
		if q.Get("method") == "track.getInfo" && lastfmEndpointDecode(q.Get("artist")) == "Solo" {
			own.Add(1)
			<-release
			fmt.Fprint(w, trackJSON("mb-solo", 5000, 0))
			return
		}
		http.NotFound(w, r)
	}))
	t.Cleanup(srv.Close)
	col := &lastfmCatalogMatcher{apiKey: "k", baseURL: srv.URL, hc: srv.Client(),
		cache: map[string]lastfmCatalogDecision{}, tops: map[string][]lastfmTopTrack{}}
	var wg sync.WaitGroup
	results := make([]string, 2)
	for i := range 2 {
		wg.Go(func() {
			a, tr, settled := col.resolveWith(context.Background(), "Solo", "Song", 0, scopeAll, true)
			results[i] = fmt.Sprintf("%s/%s/%v", a, tr, settled)
		})
	}
	deadline := time.Now().Add(2 * time.Second)
	for own.Load() == 0 && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	// 给后到的那次 100 毫秒去撞服务器:没有合并的话这段时间里原样那条会被查第二次。
	for end := time.Now().Add(100 * time.Millisecond); own.Load() < 2 && time.Now().Before(end); {
		time.Sleep(time.Millisecond)
	}
	close(release)
	wg.Wait()
	if n := own.Load(); n != 1 {
		t.Fatalf("同一首同时判该只联网一次,原样那条查了 %d 次", n)
	}
	if results[0] != "Solo/Song/true" || results[1] != results[0] {
		t.Fatalf("两次都该拿到 keep:%v", results)
	}
}

// MV 这类不是音频的,编目判定按曲长未知(同 Last.fm 那一路);曲长两种数字类型都认(待重发队列读回来是 float64)。
func TestLBCatalogDuration(t *testing.T) {
	m := lbTrackMeta{AdditionalInfo: map[string]any{"duration_ms": int64(200500)}}
	if d := lbCatalogDuration(m); d != 200.5 {
		t.Fatalf("got %v", d)
	}
	m.AdditionalInfo["duration_ms"] = float64(1000)
	if d := lbCatalogDuration(m); d != 1 {
		t.Fatalf("float64 got %v", d)
	}
	m.notAudio = true
	if d := lbCatalogDuration(m); d != 0 {
		t.Fatalf("不是音频的按未知,got %v", d)
	}
}

// 两页各存一份写法:ListenBrainz 选「仅第一位」、Last.fm 没选时 ListenBrainz 截第一位、Last.fm 不截;反过来同样各按各的。
func TestLBWriteUsesItsOwnRule(t *testing.T) {
	resetLBLookupForTest(t)
	withLBCatalog(t, nil)
	meta := lbTrackMeta{ArtistName: "Khalil Fong & Fiona Sit", TrackName: "Love Song", AdditionalInfo: map[string]any{}}

	setMatch(t, lastfmMatchRaw, false, false, false)
	withLBCustom(t, false, false, true)
	if got := applyLBWriteMode(meta); got.ArtistName != "Khalil Fong" {
		t.Fatalf("ListenBrainz 选了仅第一位,got %q", got.ArtistName)
	}
	if a, _ := resolveScrobbleTags(context.Background(), nil, meta.ArtistName, meta.TrackName, 0); a != meta.ArtistName {
		t.Fatalf("Last.fm 没选仅第一位,got %q", a)
	}

	setMatch(t, lastfmMatchCustom, false, false, true)
	withLBCustom(t, false, false, false)
	if got := applyLBWriteMode(meta); got.ArtistName != meta.ArtistName {
		t.Fatalf("ListenBrainz 歌手原始,got %q", got.ArtistName)
	}
	if a, _ := resolveScrobbleTags(context.Background(), nil, meta.ArtistName, meta.TrackName, 0); a != "Khalil Fong" {
		t.Fatalf("Last.fm 选了仅第一位,got %q", a)
	}
}
