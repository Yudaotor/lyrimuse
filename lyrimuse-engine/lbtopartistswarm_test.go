package main

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync"
	"testing"
	"time"
)

// fakeLBArtistStats 是 ListenBrainz 歌手榜统计的假服务器:按 range 回不同的行;status 非 0 时一律回这个状态码。
type fakeLBArtistStats struct {
	mu     sync.Mutex
	ranges []string
	status int
	rows   map[string]string
}

func newFakeLBArtistStats(t *testing.T, rows map[string]string) (*httptest.Server, *fakeLBArtistStats) {
	t.Helper()
	f := &fakeLBArtistStats{rows: rows}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		f.mu.Lock()
		defer f.mu.Unlock()
		if !strings.HasPrefix(r.URL.Path, "/1/stats/user/alice/artists") || r.Header.Get("Authorization") != "" {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		rng := r.URL.Query().Get("range")
		f.ranges = append(f.ranges, rng)
		if f.status != 0 {
			w.WriteHeader(f.status)
			return
		}
		body, ok := f.rows[rng]
		if !ok {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		fmt.Fprintf(w, `{"payload":{"artists":[%s],"range":%q}}`, body, rng)
	}))
	t.Cleanup(srv.Close)
	return srv, f
}

func (f *fakeLBArtistStats) count() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return len(f.ranges)
}

func lbWarmEnv(lbRoot string, lastfm bool) digestEnv {
	cfg := &config{Token: "lb-token", User: "alice"}
	if lastfm {
		cfg.LastfmUser, cfg.LastfmAPIKey = "someone", "read-key"
	}
	return digestEnv{ctx: context.Background(), cfg: cfg, lbRoot: lbRoot}
}

// useWarmCapture 换掉后台预热,把喂进去的条目原样交出来。
func useWarmCapture(t *testing.T) chan []lastfmChartEntry {
	t.Helper()
	saved := warmTopArtistIdentities
	t.Cleanup(func() { warmTopArtistIdentities = saved })
	got := make(chan []lastfmChartEntry, 2)
	warmTopArtistIdentities = func(entries []lastfmChartEntry, budget int) {
		if budget != topArtistsFetchPool {
			t.Errorf("预算应沿用 topArtistsFetchPool,got %d", budget)
		}
		got <- entries
	}
	return got
}

func waitWarm(t *testing.T, ch chan []lastfmChartEntry) []lastfmChartEntry {
	t.Helper()
	select {
	case e := <-ch:
		return e
	case <-time.After(3 * time.Second):
		t.Fatal("应起后台预热")
		return nil
	}
}

var lbWarmRows = map[string]string{
	"this_week":  `{"artist_name":"周杰倫","artist_mbid":"mb-jay","listen_count":16},{"artist_name":"Khalil Fong","artist_mbid":"mb-khalil","listen_count":9}`,
	"this_month": `{"artist_name":"周杰倫","artist_mbid":"mb-jay","listen_count":61}`,
	"all_time":   `{"artist_name":"Jay Chou","artist_mbid":"mb-jay","listen_count":120},{"artist_name":"","listen_count":3},{"artist_name":"khalil fong","listen_count":2}`,
}

// 没连 Last.fm、只连 ListenBrainz:四档歌手榜按近期在前接起来(同名只留一次、空名丢掉),带 mbid 喂给预热;一天只取一轮。
func TestTopArtistsDigestWarmsFromListenBrainzWithoutLastfm(t *testing.T) {
	warmed := useWarmCapture(t)
	srv, f := newFakeLBArtistStats(t, lbWarmRows)
	p := &poller{}
	now := time.Date(2026, 12, 9, 10, 0, 0, 0, time.Local)

	p.topArtistsDigest(now, lbWarmEnv(srv.URL, false))

	got := waitWarm(t, warmed)
	want := []lastfmChartEntry{
		{Name: "周杰倫", PlayCount: 16, Mbid: "mb-jay"},
		{Name: "Khalil Fong", PlayCount: 9, Mbid: "mb-khalil"},
		{Name: "Jay Chou", PlayCount: 120, Mbid: "mb-jay"},
	}
	if fmt.Sprint(got) != fmt.Sprint(want) {
		t.Fatalf("预热条目 = %+v, want %+v", got, want)
	}
	if strings.Join(f.ranges, ",") != strings.Join(lbChartRanges, ",") {
		t.Fatalf("应按四档取: %q", f.ranges)
	}
	p.topArtistsDigest(now.Add(time.Hour), lbWarmEnv(srv.URL, false))
	if f.count() != len(lbChartRanges) {
		t.Errorf("一天内不该再取,取了 %d 次", f.count())
	}
}

// 连着 Last.fm 但歌手榜被拒(要 Pro):改走 ListenBrainz;Last.fm 取得到时不碰 ListenBrainz。
func TestTopArtistsDigestFallsBackToListenBrainzWhenLastfmRejected(t *testing.T) {
	now := time.Date(2026, 12, 9, 10, 0, 0, 0, time.Local)
	t.Run("被拒", func(t *testing.T) {
		warmed := useWarmCapture(t)
		useFakeLastfmRead(t, map[string]string{})
		srv, f := newFakeLBArtistStats(t, lbWarmRows)
		p := &poller{}
		p.topArtistsDigest(now, lbWarmEnv(srv.URL, true))
		if got := waitWarm(t, warmed); len(got) != 3 || f.count() != len(lbChartRanges) {
			t.Fatalf("Last.fm 被拒应改用 ListenBrainz 歌手榜预热: %d 条, %d 次请求", len(got), f.count())
		}
	})
	t.Run("Last.fm 正常", func(t *testing.T) {
		warmed := useWarmCapture(t)
		useFakeLastfmRead(t, topArtistsRoute(3))
		srv, f := newFakeLBArtistStats(t, lbWarmRows)
		p := &poller{}
		p.topArtistsDigest(now, lbWarmEnv(srv.URL, true))
		if got := waitWarm(t, warmed); len(got) != 3 || got[0].Name != "Artist00" {
			t.Fatalf("Last.fm 取得到时用 Last.fm 的榜: %+v", got)
		}
		if f.count() != 0 {
			t.Errorf("Last.fm 取得到时不该取 ListenBrainz,取了 %d 次", f.count())
		}
	})
	t.Run("ListenBrainz 也取不到", func(t *testing.T) {
		warmed := useWarmCapture(t)
		srv, f := newFakeLBArtistStats(t, lbWarmRows)
		f.status = http.StatusServiceUnavailable
		p := &poller{}
		p.topArtistsDigest(now, lbWarmEnv(srv.URL, false))
		select {
		case e := <-warmed:
			t.Fatalf("四档都失败不该预热: %+v", e)
		case <-time.After(50 * time.Millisecond):
		}
	})
	t.Run("两边都没连", func(t *testing.T) {
		useWarmCapture(t)
		srv, f := newFakeLBArtistStats(t, lbWarmRows)
		env := lbWarmEnv(srv.URL, false)
		env.cfg.Token = ""
		(&poller{}).topArtistsDigest(now, env)
		if f.count() != 0 {
			t.Errorf("没连 ListenBrainz 不该取,取了 %d 次", f.count())
		}
	})
}

// platformPagesDigest 只连 ListenBrainz 时也跑:歌手取 ListenBrainz 四档歌手榜;两边都没连不取。
// (假服务器四档都回 204、沙盒 HOME 下没有预取清单,这一轮什么都不查,不会碰 MusicBrainz。)
func TestPlatformPagesDigestRunsWithListenBrainzOnly(t *testing.T) {
	resetPlatformPagesForTest(t)
	srv, f := newFakeLBArtistStats(t, map[string]string{})
	env := lbWarmEnv(srv.URL, false)
	(&poller{}).platformPagesDigest(time.Unix(1_800_000_000, 0), env)
	if strings.Join(f.ranges, ",") != strings.Join(lbChartRanges, ",") {
		t.Fatalf("只连 ListenBrainz 时应取四档歌手榜: %q", f.ranges)
	}
	resetPlatformPagesForTest(t)
	env.cfg.Token = ""
	(&poller{}).platformPagesDigest(time.Unix(1_800_000_000, 0), env)
	if f.count() != len(lbChartRanges) {
		t.Errorf("两边都没连不该取榜,共取了 %d 次", f.count())
	}
}

// lbChartRanges 跟 App ListenBrainz 榜单的四档是同一组 range(Core ListenBrainzStats.Range)。
// 四档里有一档取失败,其余几档照用;四档都失败才报错。
func TestLBTopArtistsPoolPartialFailure(t *testing.T) {
	fail := map[string]bool{"this_week": true}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		rng := r.URL.Query().Get("range")
		if fail[rng] || fail["*"] {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		if rng != "all_time" {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		fmt.Fprint(w, `{"payload":{"artists":[{"artist_name":"Jay Chou","artist_mbid":"mb-jay","listen_count":120}]}}`)
	}))
	t.Cleanup(srv.Close)
	got, err := lbTopArtistsPool(context.Background(), srv.URL, "alice")
	if err != nil || len(got) != 1 || got[0].Mbid != "mb-jay" {
		t.Fatalf("一档失败其余照用,got %v err %v", got, err)
	}
	fail["*"] = true
	if got, err := lbTopArtistsPool(context.Background(), srv.URL, "alice"); err == nil {
		t.Fatalf("四档都失败该报错,got %v", got)
	}
}

func TestLBChartRangesMatchSwift(t *testing.T) {
	src, err := os.ReadFile("../lyrimuse/Sources/LyrimuseCore/Local/ListenBrainzStats.swift")
	if err != nil {
		t.Fatal(err)
	}
	if !containsCode(string(src), `case thisWeek = "this_week", thisMonth = "this_month", thisYear = "this_year", allTime = "all_time"`) ||
		strings.Join(lbChartRanges, ",") != "this_week,this_month,this_year,all_time" {
		t.Fatal("lbChartRanges 要跟 ListenBrainzStats.Range 的四档一致")
	}
}
