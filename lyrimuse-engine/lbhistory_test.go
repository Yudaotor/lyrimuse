package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// lbHistPlay 是造收听历史文件用的一次收听。fold 是 App PlayCountFold.key 的桶。
type lbHistPlay struct {
	fold, artist, title, album string
	at                         int64
}

// lbHistoryJSON 按 App ListenBrainzHistorySync.Stored 的形状造一份收听历史(全放进 settled)。
func lbHistoryJSON(t *testing.T, schema int, user string, covered int64, plays []lbHistPlay) []byte {
	t.Helper()
	type play struct {
		T int64 `json:"t"`
		A *int  `json:"a,omitempty"`
	}
	type form struct {
		Artist string   `json:"artist"`
		Title  string   `json:"title"`
		Count  int      `json:"count"`
		First  int64    `json:"first"`
		Last   int64    `json:"last"`
		Plays  []play   `json:"plays"`
		Albums []string `json:"albums,omitempty"`
	}
	forms := map[string][]form{}
	for _, p := range plays {
		bucket := forms[p.fold]
		i := -1
		for j := range bucket {
			if bucket[j].Artist == p.artist && bucket[j].Title == p.title {
				i = j
			}
		}
		if i < 0 {
			bucket = append(bucket, form{Artist: p.artist, Title: p.title, First: p.at, Last: p.at, Plays: []play{}})
			i = len(bucket) - 1
		}
		f := &bucket[i]
		f.Count++
		f.First, f.Last = min(f.First, p.at), max(f.Last, p.at)
		pl := play{T: p.at}
		if p.album != "" {
			a := -1
			for k, name := range f.Albums {
				if name == p.album {
					a = k
				}
			}
			if a < 0 {
				f.Albums = append(f.Albums, p.album)
				a = len(f.Albums) - 1
			}
			pl.A = &a
		}
		f.Plays = append(f.Plays, pl)
		forms[p.fold] = bucket
	}
	b, err := json.Marshal(map[string]any{
		"schema": schema, "user": user, "settledThrough": covered - 3*86400, "coveredThrough": covered, "source": "paging",
		"settled": map[string]any{"forms": forms, "count": len(plays), "days": map[string]int{}, "hours": map[string][]int{}},
		"tail":    map[string]any{"forms": map[string]any{}, "count": 0, "days": map[string]int{}, "hours": map[string][]int{}},
	})
	if err != nil {
		t.Fatal(err)
	}
	return b
}

// useLBLocalFiles 把收听历史和榜单缓存换成临时文件(内容为 nil 的不写)。
func useLBLocalFiles(t *testing.T, history, charts []byte) {
	t.Helper()
	dir := t.TempDir()
	hp, cp := filepath.Join(dir, "history.json"), filepath.Join(dir, "charts.json")
	for path, body := range map[string][]byte{hp: history, cp: charts} {
		if body != nil {
			if err := os.WriteFile(path, body, 0o644); err != nil {
				t.Fatal(err)
			}
		}
	}
	savedH, savedC := lbHistoryPath, lbChartsCachePath
	lbHistoryPath = func() string { return hp }
	lbChartsCachePath = func() string { return cp }
	t.Cleanup(func() { lbHistoryPath, lbChartsCachePath = savedH, savedC })
}

func TestLoadLBHistoryRequiresPerPlayFormat(t *testing.T) {
	plays := []lbHistPlay{
		{"test band alpha|song a", "Test Band Alpha", "Song A", "Alpha Album", 300},
		{"test band alpha|song a", "Test Band Alpha", "Song A", "", 100},
		{"test band beta|song b", "Test Band Beta", "Song B", "Beta Album", 200},
	}
	dir := t.TempDir()
	write := func(name string, body []byte) string {
		p := filepath.Join(dir, name)
		if err := os.WriteFile(p, body, 0o644); err != nil {
			t.Fatal(err)
		}
		return p
	}
	good := write("good.json", lbHistoryJSON(t, lbHistorySchema, "Alice", 1000, plays))
	h := loadLBHistory(good, "alice")
	if h == nil || !h.covers(1000) || h.covers(1001) {
		t.Fatalf("账号不分大小写、覆盖到 coveredThrough: %+v", h)
	}
	got := h.listens(100, 300)
	if len(got) != 2 || got[0].ListenedAt != 200 || got[0].Release != "Beta Album" || got[0].Fold != "test band beta|song b" ||
		got[1].ListenedAt != 100 || got[1].Release != "" {
		t.Errorf("[100, 300) 新的在前、专辑按下标取: %+v", got)
	}
	if c := h.artistCountsBefore(300); c["Test Band Alpha"] != 1 || c["Test Band Beta"] != 1 {
		t.Errorf("300 之前各一次: %v", c)
	}
	if loadLBHistory(good, "bob") != nil {
		t.Error("账号对不上不用")
	}
	if loadLBHistory(write("v1.json", lbHistoryJSON(t, 1, "alice", 1000, plays)), "alice") != nil {
		t.Error("不是逐条格式不用")
	}
	noPlays := strings.Replace(string(lbHistoryJSON(t, lbHistorySchema, "alice", 1000, plays[2:])), `"plays":[{"t":200,"a":0}]`, `"plays":null`, 1)
	if !strings.Contains(noPlays, `"plays":null`) || loadLBHistory(write("noplays.json", []byte(noPlays)), "alice") != nil {
		t.Error("有写法只有次数时不用")
	}
	short := strings.Replace(string(lbHistoryJSON(t, lbHistorySchema, "alice", 1000, plays[2:])), `"count":1,"first"`, `"count":2,"first"`, 1)
	if !strings.Contains(short, `"count":2,"first"`) || loadLBHistory(write("short.json", []byte(short)), "alice") != nil {
		t.Error("逐条条数跟次数对不上不用")
	}
	if loadLBHistory(filepath.Join(dir, "missing.json"), "alice") != nil {
		t.Error("没有文件")
	}
}

// lbMonthFixture:11 月(本地时间)的一份收听历史和榜单缓存,见各条注释。
func lbMonthFixture(t *testing.T, covered int64) (from, to time.Time) {
	t.Helper()
	from = time.Date(2026, 11, 1, 0, 0, 0, 0, time.Local)
	to = from.AddDate(0, 1, 0)
	at := func(d time.Time, h int) int64 { return d.Add(time.Duration(h) * time.Hour).Unix() }
	oct, sep := from.AddDate(0, -1, 0), from.AddDate(0, -2, 0)
	const alphaFold = "test band alpha|song a"
	plays := []lbHistPlay{
		{"test band gamma|old song", "Test Band Gamma", "Old Song", "", at(sep, 5)}, // 9 月听过:老歌手
		{alphaFold, "Test Band Alpha", "Song A", "Alpha Album", at(oct, 5)},         // 10 月两次:上一期
		{alphaFold, "Test Band Alpha", "Song A", "Alpha Album", at(oct, 6)},
		// 11 月十次:同一折叠键三种写法 5 次(全大写那种最多,不挑它;带副题那种名字键不同,只靠折叠键并进来)
		{alphaFold, "Test Band Alpha", "Song A", "Alpha Album", at(from, 1)},
		{alphaFold, "Test Band Alpha", "Song A", "Alpha Album", at(from, 2)},
		{alphaFold, "TEST BAND ALPHA", "SONG A (REMASTERED)", "ALPHA ALBUM", at(from, 3)},
		{alphaFold, "TEST BAND ALPHA", "SONG A", "ALPHA ALBUM", at(from, 4)},
		{alphaFold, "TEST BAND ALPHA", "SONG A", "ALPHA ALBUM", at(from, 5)},
		{"test band alpha feat. guest singer|duet", "Test Band Alpha feat. Guest Singer", "Duet", "", at(from, 6)}, // 合唱归首位
		{"test band gamma|old song", "Test Band Gamma", "Old Song", "", at(from, 7)},
		{"test band delta|new song", "Test Band Delta", "New Song", "Delta Album", at(from, 8)}, // 新歌手
		{"test band delta|new song", "Test Band Delta", "New Song", "Delta Album", at(from, 9)},
		{"test band epsilon|x", "Test Band Epsilon", "X", "", at(from, 10)}, // 新歌手
		{alphaFold, "Test Band Alpha", "Song A", "Alpha Album", at(to, 1)},  // 12 月:不算
	}
	charts := `{"user":"alice","chartsVersion":5,"charts":{
		"artists|overall":[{"name":"Test Band Alpha (Official)","playcount":9,"artistNames":["Test Band Alpha","TEST BAND ALPHA"]}],
		"tracks|overall":[{"name":"New song","detail":"Test Band Delta","playcount":2}],
		"albums|overall":[{"name":"Alpha album","detail":"Test Band Alpha","playcount":7,
			"imageURL":"https://coverartarchive.org/release/rel-a/front-250"}]}}`
	useLBLocalFiles(t, lbHistoryJSON(t, lbHistorySchema, "Alice", covered, plays), []byte(charts))
	return from, to
}

// noListensServer:收听记录接口一被请求就算失败(本机历史够用时不该翻接口)。
func noListensServer(t *testing.T) (*httptest.Server, *atomic.Int32) {
	t.Helper()
	var hits atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		http.Error(w, "unexpected", http.StatusInternalServerError)
	}))
	t.Cleanup(srv.Close)
	return srv, &hits
}

// 月报 ListenBrainz 源:本机收听历史覆盖到期末就按它逐条算,一个接口请求都不发;次数、上一期、新歌手按历史数,歌手按
// 歌手榜合并、名字对「全部」档,歌曲按折叠键并、不挑全大写,专辑名和封面对「全部」档。见 12 章决策 150。
func TestLBMonthlyDigestFromLocalHistory(t *testing.T) {
	useDigestFeatures(t, featureFlags{DigestTopN: 3})
	from, to := lbMonthFixture(t, time.Date(2026, 12, 1, 1, 0, 0, 0, time.Local).Unix())
	srv, hits := noListensServer(t)
	stats, err := listenbrainzDigestStats(context.Background(), srv.URL, "alice", from.Unix(), to.Unix())
	if err != nil {
		t.Fatal(err)
	}
	cfg := &config{User: "alice", APIRoot: srv.URL}
	addDigestExtras(digestEnv{ctx: context.Background(), cfg: cfg, lbRoot: srv.URL}, digestSourceListenBrainz,
		calendarDigestPeriod(calendarDigestMonthly, from, to), &stats, to.Add(time.Hour))
	if hits.Load() != 0 {
		t.Errorf("本机历史够用时不该请求接口, got %d 次", hits.Load())
	}
	if stats.TotalPlays != 10 || stats.Truncated || stats.PrevPlays != 2 || stats.PrevLabel == "" {
		t.Errorf("11 月 10 次、上一期 2 次: total=%d truncated=%v prev=%d %q", stats.TotalPlays, stats.Truncated, stats.PrevPlays, stats.PrevLabel)
	}
	if len(stats.TopArtists) == 0 || stats.TopArtists[0] != (digestTally{Name: "Test Band Alpha (Official)", Count: 6}) {
		t.Errorf("歌手:两种写法和合唱并成一行、名字取全部档: %+v", stats.TopArtists)
	}
	if len(stats.TopTracks) == 0 || stats.TopTracks[0] != (digestTally{Name: "Song A", Sub: "Test Band Alpha", Count: 5}) {
		t.Errorf("歌曲:同一折叠键并起来、不挑全大写: %+v", stats.TopTracks)
	}
	if len(stats.TopTracks) < 2 || stats.TopTracks[1] != (digestTally{Name: "New song", Sub: "Test Band Delta", Count: 2}) {
		t.Errorf("歌曲:对得上全部档的用那一行的写法: %+v", stats.TopTracks)
	}
	if len(stats.TopAlbums) == 0 || stats.TopAlbums[0] != (digestTally{Name: "Alpha album", Sub: "Test Band Alpha", Count: 5}) ||
		stats.CoverURL != "https://coverartarchive.org/release/rel-a/front-500" {
		t.Errorf("专辑:名字和封面取全部档: %+v cover=%q", stats.TopAlbums, stats.CoverURL)
	}
	if stats.NewArtists != 2 || strings.Join(stats.NewArtistNames, ",") != "Test Band Delta,Test Band Epsilon" {
		t.Errorf("新歌手:期初之前一次都没听过的两位: %d %v", stats.NewArtists, stats.NewArtistNames)
	}
}

// 本机收听历史没覆盖到期末(App 还没刷新尾段)时逐条翻接口,不用历史里那截不全的数。
func TestLBMonthlyDigestFallsBackToListensAPI(t *testing.T) {
	from, to := lbMonthFixture(t, time.Date(2026, 11, 30, 0, 0, 0, 0, time.Local).Unix())
	srv := lbPeriodListensServer(t, from.Add(time.Hour).Unix())
	stats, err := listenbrainzDigestStats(context.Background(), srv.URL, "alice", from.Unix(), to.Unix())
	if err != nil {
		t.Fatal(err)
	}
	if stats.TotalPlays != 5 || stats.lbHistory != nil {
		t.Errorf("应按接口的 5 条算: total=%d history=%v", stats.TotalPlays, stats.lbHistory != nil)
	}
}

// 端到端:月报推出去的正文用的是本机历史算的数,一个接口请求都不发。
func TestCalendarDigestPushesFromLocalHistory(t *testing.T) {
	lbMonthFixture(t, time.Date(2026, 12, 1, 1, 0, 0, 0, time.Local).Unix())
	srv, hits := noListensServer(t)
	sink, n, last := pushSink(t)
	p := lbOnlyPoller(srv.URL, sink.URL, t.TempDir()+"/monthly.json")
	p.cfg.User = "alice"
	p.calendarDigest(time.Date(2026, 12, 2, 10, 0, 0, 0, time.Local), p.digestEnvSnapshot(), calendarDigestMonthly, &p.monthlyRun, true, digestSourceListenBrainz)
	if *n != 1 || hits.Load() != 0 || p.monthlyRun.state.load() != "2026-11" {
		t.Fatalf("推一次、不请求接口: pushes=%d hits=%d state=%q", *n, hits.Load(), p.monthlyRun.state.load())
	}
	if !strings.Contains(*last, "10 次") || !strings.Contains(*last, "Test Band Alpha (Official)") {
		t.Errorf("正文: %s", *last)
	}
}

// 歌曲、专辑挑显示写法:次数最多的那种是全大写、另有只差大小写的写法时用另一种;没有别的写法时照用。
func TestLBTallyBucketShownAvoidsShouting(t *testing.T) {
	b := &lbTallyBucket{}
	for range 3 {
		b.add("SONG A", "TEST BAND", "")
	}
	b.add("Song A", "Test Band", "")
	if w := b.shown(); w.name != "Song A" || w.artist != "Test Band" {
		t.Errorf("got %+v", w)
	}
	only := &lbTallyBucket{}
	only.add("SONG B", "TEST BAND", "")
	if w := only.shown(); w.name != "SONG B" {
		t.Errorf("只有全大写一种照用: %+v", w)
	}
}

func TestLBCoverURL250To500(t *testing.T) {
	if got := lbCoverURL250To500("https://coverartarchive.org/release/x/front-250"); got != "https://coverartarchive.org/release/x/front-500" {
		t.Errorf("got %q", got)
	}
	if got := lbCoverURL250To500("https://example.com/a-250"); got != "https://example.com/a-250" {
		t.Errorf("别的地址不动: %q", got)
	}
}

// 本机收听历史这一路:榜单缓存里头号专辑没有封面时,从这张专辑这一期最近一次收听起往回要一页,取第一条同专辑、带封面的
// (最近那条没匹配到封面、中间夹着别的专辑都跳过)。
func TestLBHistoryDigestFetchesTopAlbumCoverOnce(t *testing.T) {
	useDigestFeatures(t, featureFlags{DigestTopN: 3})
	from, to := lbMonthFixture(t, time.Date(2026, 12, 1, 1, 0, 0, 0, time.Local).Unix())
	charts, err := os.ReadFile(lbChartsCachePath())
	if err != nil {
		t.Fatal(err)
	}
	noImage := strings.Replace(string(charts), `"imageURL":"https://coverartarchive.org/release/rel-a/front-250"`, `"imageURL":""`, 1)
	if noImage == string(charts) {
		t.Fatal("夹具里没有封面那一行")
	}
	if err := os.WriteFile(lbChartsCachePath(), []byte(noImage), 0o644); err != nil {
		t.Fatal(err)
	}
	latest := from.Add(5 * time.Hour).Unix() // 11 月里 Alpha Album 最近一次
	var queries []string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		queries = append(queries, r.URL.RawQuery)
		serveLBListens(w, r, []int64{latest + 10, latest, latest - 10, latest - 20}, func(ts int64) string {
			switch ts {
			case latest - 10: // 别的专辑,带封面
				return fmt.Sprintf(`{"listened_at":%d,"track_metadata":{"track_name":"x","artist_name":"Test Band Beta","release_name":"Beta Album",`+
					`"mbid_mapping":{"caa_release_mbid":"rel-b","caa_id":7}}}`, ts)
			case latest - 20:
				return fmt.Sprintf(`{"listened_at":%d,"track_metadata":{"track_name":"Song A","artist_name":"Test Band Alpha","release_name":"Alpha Album",`+
					`"mbid_mapping":{"caa_release_mbid":"rel-a","caa_id":42}}}`, ts)
			}
			return fmt.Sprintf(`{"listened_at":%d,"track_metadata":{"track_name":"SONG A","artist_name":"TEST BAND ALPHA","release_name":"ALPHA ALBUM"}}`, ts)
		})
	}))
	t.Cleanup(srv.Close)
	stats, err := listenbrainzDigestStats(context.Background(), srv.URL, "alice", from.Unix(), to.Unix())
	if err != nil {
		t.Fatal(err)
	}
	if stats.CoverURL != "" {
		t.Fatalf("聚合时缓存里没有封面, got %q", stats.CoverURL)
	}
	cfg := &config{User: "alice", APIRoot: srv.URL}
	addDigestExtras(digestEnv{ctx: context.Background(), cfg: cfg, lbRoot: srv.URL}, digestSourceListenBrainz,
		calendarDigestPeriod(calendarDigestMonthly, from, to), &stats, to.Add(time.Hour))
	want := fmt.Sprintf("count=%d&max_ts=%d", lbAlbumCoverProbe, latest+1)
	if len(queries) != 1 || queries[0] != want {
		t.Errorf("只发一个请求、从最近一次那条往回: %v, want [%s]", queries, want)
	}
	if stats.CoverURL != caaCoverURL("rel-a", 42) {
		t.Errorf("封面: %q", stats.CoverURL)
	}
}
