package main

import (
	"context"
	"fmt"
	"os"
	"regexp"
	"strconv"
	"strings"
	"testing"
	"time"
)

// 夹具取自真机:Apple Music 放《When Doves Cry》的杜比全景声版,播放状态报 365.792s;同一个目录 ID 的 iTunes lookup
// 是立体声版 353.476s、专辑《Purple Rain》第 6 首。
const (
	atmosDovesID       = int64(1229320475)
	atmosDovesReported = 365.792
	atmosDovesCatalog  = 353.476
)

func atmosDovesTrack() appleCatalogTrack {
	return appleCatalogTrack{TrackName: "When Doves Cry", ArtistName: "Prince & The Revolution", AlbumName: "Purple Rain",
		AlbumID: 1229320167, TrackNumber: 6, DurationSecs: atmosDovesCatalog}
}

func atmosDovesCandidate() appleCatalogCandidate {
	return appleCatalogCandidate{hintKey: legacyEnrichKey("Prince & The Revolution", "When Doves Cry", "Purple Rain"),
		trackID: atmosDovesID, trackNumber: 6, title: "When Doves Cry", album: "Purple Rain"}
}

// seedSpatialCatalog:空的目录缓存(不落盘);inflight 时把这个 ID 记成查询在路上。还原交给 t.Cleanup。
func seedSpatialCatalog(t *testing.T, inflight bool) {
	t.Helper()
	appleCatalogMu.Lock()
	prevCache, prevByTrack, prevInflight, prevMisses, prevPath := appleCatalogCache, appleCatalogByTrack, appleCatalogInflight, appleCatalogMisses, appleCatalogPath
	appleCatalogPath = ""
	appleCatalogCache = map[string]appleCatalogTrack{}
	appleCatalogByTrack = map[string]appleCatalogTrack{}
	appleCatalogInflight = map[int64]bool{}
	appleCatalogMisses = map[int64]int{}
	if inflight {
		appleCatalogInflight[atmosDovesID] = true
	}
	appleCatalogMu.Unlock()
	prevWait := appleCatalogFirstResolveWait
	t.Cleanup(func() {
		appleCatalogMu.Lock()
		appleCatalogCache, appleCatalogByTrack, appleCatalogInflight, appleCatalogMisses, appleCatalogPath = prevCache, prevByTrack, prevInflight, prevMisses, prevPath
		appleCatalogMu.Unlock()
		appleCatalogFirstResolveWait = prevWait
	})
}

// landAppleCatalogLookup:过 after 之后查询回来,条目进缓存、在飞标记清掉(prefetchAppleCatalogTrack 收尾那一步)。
func landAppleCatalogLookup(id int64, tr appleCatalogTrack, after time.Duration) {
	go func() {
		time.Sleep(after)
		appleCatalogMu.Lock()
		appleCatalogCache[fmt.Sprint(id)] = tr
		delete(appleCatalogInflight, id)
		appleCatalogMu.Unlock()
	}()
}

// 区间两头:差 0.5 秒以内是同一份母带的零头,超过 15 秒不是同一首的另一版混音;两个方向一样算。
func TestSpatialDurationGap(t *testing.T) {
	cases := []struct {
		playing, catalog float64
		want             bool
	}{
		{atmosDovesReported, atmosDovesCatalog, true},
		{353.476 + 0.5, 353.476, false},
		{353.476 + 0.501, 353.476, true},
		{353.476 + 15, 353.476, true},
		{353.476 + 15.001, 353.476, false},
		{353.476 - 12, 353.476, true},
		{353.476 - 0.2, 353.476, false},
		{0, 353.476, false},
		{365.792, 0, false},
		{0, 12, false},
		{8, 0, false},
	}
	for _, c := range cases {
		if got := spatialDurationGap(c.playing, c.catalog); got != c.want {
			t.Errorf("spatialDurationGap(%.3f, %.3f) = %v, want %v", c.playing, c.catalog, got, c.want)
		}
	}
}

// 区间那对数跟 App 侧是同一对(App 按它认空间音频版、挑进度条的分母),两边各写一份,这里核对数值一致。
func TestSpatialDurationConstantsMatchApp(t *testing.T) {
	read := func(path, pattern string) float64 {
		t.Helper()
		src, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		m := regexp.MustCompile(pattern).FindSubmatch(src)
		if m == nil {
			t.Fatalf("%s 里找不到 %s", path, pattern)
		}
		v, err := strconv.ParseFloat(string(m[1]), 64)
		if err != nil {
			t.Fatal(err)
		}
		return v
	}
	tol := read("../lyrimuse/Sources/LyrimuseCore/Local/LocalPlaybackSource.swift", `static let spatialDurationToleranceSecs: Double = ([0-9.]+)`)
	maxSecs := read("../lyrimuse/Sources/LyrimuseCore/Playback/ProgressClock.swift", `static let spatialDurationMaxSecs: Double = ([0-9.]+)`)
	if tol != spatialDurationToleranceSecs || maxSecs != spatialDurationMaxSecs {
		t.Errorf("App 侧区间 (%v, %v],引擎 (%v, %v]", tol, maxSecs, spatialDurationToleranceSecs, spatialDurationMaxSecs)
	}
}

// 首次解析起跑时目录查询还在路上:等它回来,核对是同一首、差在区间里,按目录时长搜。
func TestFirstResolveCatalogDurationWaitsForInflightLookup(t *testing.T) {
	seedSpatialCatalog(t, true)
	appleCatalogFirstResolveWait = 2 * time.Second
	landAppleCatalogLookup(atmosDovesID, atmosDovesTrack(), 150*time.Millisecond)
	ctx := withAppleCatalogCandidate(context.Background(), atmosDovesCandidate())
	if got := firstResolveCatalogDuration(ctx, "k", atmosDovesReported); got != atmosDovesCatalog {
		t.Fatalf("全景声版首次解析的时长 = %.3f, want 目录的 %.3f", got, atmosDovesCatalog)
	}
}

// 锚点已经在缓存里:不用等,照样纠偏。
func TestFirstResolveCatalogDurationCached(t *testing.T) {
	seedSpatialCatalog(t, false)
	appleCatalogMu.Lock()
	appleCatalogCache[fmt.Sprint(atmosDovesID)] = atmosDovesTrack()
	appleCatalogMu.Unlock()
	ctx := withAppleCatalogCandidate(context.Background(), atmosDovesCandidate())
	if got := firstResolveCatalogDuration(ctx, "k", atmosDovesReported); got != atmosDovesCatalog {
		t.Fatalf("got %.3f, want %.3f", got, atmosDovesCatalog)
	}
}

// 不纠偏的几种:差在区间外、目录里不是同一首(曲名、专辑、音轨号对不上)、没挂候选(不是 Apple Music 在放)。
func TestFirstResolveCatalogDurationKeepsReported(t *testing.T) {
	seedSpatialCatalog(t, false)
	appleCatalogMu.Lock()
	appleCatalogCache[fmt.Sprint(atmosDovesID)] = atmosDovesTrack()
	appleCatalogMu.Unlock()
	ctx := withAppleCatalogCandidate(context.Background(), atmosDovesCandidate())
	for _, d := range []float64{353.9, 353.0, atmosDovesCatalog + 15.2, 150} {
		if got := firstResolveCatalogDuration(ctx, "k", d); got != d {
			t.Errorf("差在区间外:%.3f 不该改成 %.3f", d, got)
		}
	}
	for name, c := range map[string]appleCatalogCandidate{
		"曲名不同":  {trackID: atmosDovesID, trackNumber: 6, title: "When Doves Cry (Extended)", album: "Purple Rain"},
		"专辑不同":  {trackID: atmosDovesID, trackNumber: 6, title: "When Doves Cry", album: "The Hits 2"},
		"音轨号不同": {trackID: atmosDovesID, trackNumber: 9, title: "When Doves Cry", album: "Purple Rain"},
	} {
		if got := firstResolveCatalogDuration(withAppleCatalogCandidate(context.Background(), c), "k", atmosDovesReported); got != atmosDovesReported {
			t.Errorf("%s:不是同一首,不该改成 %.3f", name, got)
		}
	}
	if got := firstResolveCatalogDuration(context.Background(), "k", atmosDovesReported); got != atmosDovesReported {
		t.Errorf("没挂候选:不该改成 %.3f", got)
	}
}

// 查询没在路上(没发过、Apple 答了没有)立刻按报的时长走,不另发请求;在路上但等满上限也没回来,同样按报的走。
func TestFirstResolveCatalogDurationDoesNotWaitWithoutLookup(t *testing.T) {
	seedSpatialCatalog(t, false)
	appleCatalogFirstResolveWait = 2 * time.Second
	ctx := withAppleCatalogCandidate(context.Background(), atmosDovesCandidate())
	start := time.Now()
	if got := firstResolveCatalogDuration(ctx, "k", atmosDovesReported); got != atmosDovesReported {
		t.Fatalf("got %.3f", got)
	}
	if el := time.Since(start); el > 50*time.Millisecond {
		t.Errorf("没有在飞的查询也等了 %s", el)
	}
	appleCatalogMu.Lock()
	inflight := len(appleCatalogInflight)
	appleCatalogMu.Unlock()
	if inflight != 0 {
		t.Errorf("不该另发查询")
	}

	seedSpatialCatalog(t, true)
	appleCatalogFirstResolveWait = 2 * time.Second
	start = time.Now()
	if got := firstResolveCatalogDuration(ctx, "k", 0); got != 0 || time.Since(start) > 50*time.Millisecond {
		t.Errorf("播放器没报时长:不补、也不等查询,got %.3f 用了 %s", got, time.Since(start))
	}
	appleCatalogFirstResolveWait = 120 * time.Millisecond
	start = time.Now()
	if got := firstResolveCatalogDuration(ctx, "k", atmosDovesReported); got != atmosDovesReported {
		t.Fatalf("等满上限:got %.3f", got)
	}
	if el := time.Since(start); el < 100*time.Millisecond || el > time.Second {
		t.Errorf("等满上限用了 %s", el)
	}
}

// 候选只记 Apple Music 报的、像目录 ID 的;只认最近一拍那一首。
func TestAppleCatalogCandidateOnlyAppleMusic(t *testing.T) {
	seedSpatialCatalog(t, true) // 在飞:liveAppCatalog 这一拍不另发查询
	appleCatalogCandidateMu.Lock()
	prev := appleCatalogCandidateLatest
	appleCatalogCandidateLatest = appleCatalogCandidate{}
	appleCatalogCandidateMu.Unlock()
	t.Cleanup(func() {
		appleCatalogCandidateMu.Lock()
		appleCatalogCandidateLatest = prev
		appleCatalogCandidateMu.Unlock()
	})
	hint := legacyEnrichKey("Prince & The Revolution", "When Doves Cry", "Purple Rain")
	if _, ok := liveAppCatalog(appleMusicBundleID, atmosDovesID, 6, "Prince & The Revolution", "When Doves Cry", "Purple Rain"); ok {
		t.Fatal("目录元数据还没到:这一拍立不起锚点")
	}
	c, ok := appleCatalogCandidateFor(appleMusicBundleID, hint)
	if !ok || c.trackID != atmosDovesID || c.trackNumber != 6 || c.title != "When Doves Cry" || c.album != "Purple Rain" {
		t.Fatalf("Apple Music 报的 ID 要记成候选, got %+v %v", c, ok)
	}
	if _, ok := appleCatalogCandidateFor(spotifyBundleID, hint); ok {
		t.Errorf("别的播放器起的解析不认 Apple Music 的候选")
	}
	if _, ok := appleCatalogCandidateFor(appleMusicBundleID, legacyEnrichKey("Prince", "Purple Rain", "Purple Rain")); ok {
		t.Errorf("别的歌不认")
	}
	noteAppleCatalogCandidate(seratoDJBundleID, 1178538974, 7, "蛋堡", "遇见", "收敛水")
	noteAppleCatalogCandidate(appleMusicBundleID, -3446272063698972557, 1, "A", "B", "C")
	if c2, ok := appleCatalogCandidateFor(appleMusicBundleID, hint); !ok || c2 != c {
		t.Errorf("Serato、本地持久 ID 不记成候选, got %+v %v", c2, ok)
	}
}

// 播放状态那一拍带出锚点的目录时长;没锚点是 0。
func TestAppPlaybackTickCatalogDuration(t *testing.T) {
	now := time.Unix(1_790_000_000, 0)
	id := atmosDovesID
	rec := appSourceRec(7, 1, 1, "When Doves Cry", now)
	rec.Player = appleMusicBundleID
	rec.Track.CatalogTrackID = &id
	d := atmosDovesReported
	rec.Track.DurationSecs = &d
	j := plainAppJudge()
	j.catalog = func(_ string, trackID int64, _ int, _, _, _ string) (float64, bool) {
		return atmosDovesCatalog, trackID == id
	}
	if tick, _ := appPlaybackTickFor(rec, appPlaybackMarks{}, now, j); tick.catalogDuration != atmosDovesCatalog {
		t.Fatalf("锚点过了:catalogDuration = %.3f", tick.catalogDuration)
	}
	other := int64(42)
	rec.Track.CatalogTrackID = &other
	if tick, _ := appPlaybackTickFor(rec, appPlaybackMarks{}, now, j); tick.catalogDuration != 0 {
		t.Errorf("锚点没过:catalogDuration = %.3f", tick.catalogDuration)
	}
}

// 「搜索候选歌词」:搜的是 Apple Music 在放、锚点核对过的这一首,给的时长差在区间里才换。
func TestSearchPlayingCatalogDuration(t *testing.T) {
	playing := appPlaybackTick{snap: snapshot{Bundle: appleMusicBundleID, Artist: "Prince & The Revolution",
		Title: "When Doves Cry", Album: "Purple Rain", Duration: atmosDovesCatalog, ReportedDuration: atmosDovesReported},
		catalogDuration: atmosDovesCatalog}
	if d, ok := searchPlayingCatalogDuration(playing, "Prince & The Revolution", "When Doves Cry", "Purple Rain", atmosDovesReported); !ok || d != atmosDovesCatalog {
		t.Fatalf("got %.3f %v", d, ok)
	}
	if _, ok := searchPlayingCatalogDuration(playing, "Prince & The Revolution", "When Doves Cry", "Purple Rain", 353.2); ok {
		t.Errorf("差在区间外不换")
	}
	if _, ok := searchPlayingCatalogDuration(playing, "Prince & The Revolution", "When Doves Cry~dur2", "Purple Rain", atmosDovesReported); ok {
		t.Errorf("搜的是别的条目(时长变体)不换")
	}
	if _, ok := searchPlayingCatalogDuration(playing, "Prince", "Purple Rain", "Purple Rain", atmosDovesReported); ok {
		t.Errorf("搜的不是在放的这首不换")
	}
	noAnchor := playing
	noAnchor.catalogDuration = 0
	if _, ok := searchPlayingCatalogDuration(noAnchor, "Prince & The Revolution", "When Doves Cry", "Purple Rain", atmosDovesReported); ok {
		t.Errorf("没有锚点不换")
	}
	spotify := playing
	spotify.snap.Bundle = spotifyBundleID
	if _, ok := searchPlayingCatalogDuration(spotify, "Prince & The Revolution", "When Doves Cry", "Purple Rain", atmosDovesReported); ok {
		t.Errorf("不是 Apple Music 在放不换")
	}
	if _, ok := searchPlayingCatalogDuration(appPlaybackTick{}, "Prince & The Revolution", "When Doves Cry", "Purple Rain", atmosDovesReported); ok {
		t.Errorf("读不到播放状态不换")
	}
}

// 接线:trackEnrichment 起首次解析时挂上候选,resolveEnrichAsync 在 resolveTrackEnrichment 之前定时长;search-lyrics 在开搜之前纠偏。
func TestSpatialCatalogDurationWired(t *testing.T) {
	src, err := os.ReadFile("enrich.go")
	if err != nil {
		t.Fatal(err)
	}
	s := string(src)
	attach := strings.Index(s, "if c, ok := appleCatalogCandidateFor(bundleID, hintKey); ok {")
	spawn := strings.Index(s, "go resolveEnrichAsync(cancelCtx, key, artist, title, album, bundleID, durationSecs, isNewTrack)")
	if attach < 0 || spawn < 0 || attach > spawn || !strings.Contains(s[attach:spawn], "cancelCtx = withAppleCatalogCandidate(cancelCtx, c)") {
		t.Error("trackEnrichment 起首次解析前要把 Apple Music 的目录 ID 候选挂上 ctx")
	}
	fix := strings.Index(s, "durationSecs = firstResolveCatalogDuration(ctx, key, durationSecs)")
	resolve := strings.Index(s, "e := resolveTrackEnrichment(ctx, key, artist, title, album, durationSecs, deviceCoverURL, early, lyricsDecisionPathFirstResolve)")
	if fix < 0 || resolve < 0 || fix > resolve {
		t.Error("resolveEnrichAsync 要在 resolveTrackEnrichment 之前按目录时长纠偏")
	}
	cli, err := os.ReadFile("searchcli.go")
	if err != nil {
		t.Fatal(err)
	}
	c := string(cli)
	note := strings.Index(c, "playing = notePlaybackIDsFromAppState(")
	corr := strings.Index(c, "if d, ok := searchPlayingCatalogDuration(playing, *artist, *title, *album, effectiveDuration); ok {")
	search := strings.Index(c, "scoredLyricCandidatesStreaming(searchCtx")
	if note < 0 || corr < 0 || search < 0 || note > corr || corr > search ||
		!strings.Contains(c[corr:search], "\t\teffectiveDuration = d\n\t}") {
		t.Error("search-lyrics 要在开搜之前按读回的播放状态纠偏时长")
	}
}
