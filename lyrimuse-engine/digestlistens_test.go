package main

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
)

// serveLBListens 按 listens 接口文档回一页:min_ts、max_ts 同给回 400;只给 max_ts(或都不给)回早于它最近的 count 条,只给
// min_ts 回晚于它最早的 count 条,都按时间倒序,两个边界都不含等号。desc 是全部收听时刻、新的在前。
func serveLBListens(w http.ResponseWriter, r *http.Request, desc []int64, item func(int64) string) {
	q := r.URL.Query()
	if q.Has("min_ts") && q.Has("max_ts") {
		http.Error(w, `{"error":"You may specify max_ts or min_ts, but not both in one call"}`, http.StatusBadRequest)
		return
	}
	count, _ := strconv.Atoi(q.Get("count"))
	if count <= 0 || count > lbListensPageSize {
		count = 25
	}
	var picked []int64
	if q.Has("min_ts") {
		minTS, _ := strconv.ParseInt(q.Get("min_ts"), 10, 64)
		for i := len(desc) - 1; i >= 0 && len(picked) < count; i-- {
			if desc[i] > minTS {
				picked = append([]int64{desc[i]}, picked...)
			}
		}
	} else {
		maxTS := int64(1) << 62
		if q.Has("max_ts") {
			maxTS, _ = strconv.ParseInt(q.Get("max_ts"), 10, 64)
		}
		for _, v := range desc {
			if v < maxTS && len(picked) < count {
				picked = append(picked, v)
			}
		}
	}
	items := make([]string, 0, len(picked))
	for _, v := range picked {
		items = append(items, item(v))
	}
	fmt.Fprintf(w, `{"payload":{"listens":[%s]}}`, strings.Join(items, ","))
}

// lbListensServer 模拟 ListenBrainz 收听记录接口:从 newest 往前每秒一条,一共 total 条。
func lbListensServer(t *testing.T, total int) (*httptest.Server, *atomic.Int32) {
	t.Helper()
	var pages atomic.Int32
	const newest = 1_000_000
	desc := make([]int64, total)
	for i := range desc {
		desc[i] = int64(newest - 1 - i)
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		pages.Add(1)
		serveLBListens(w, r, desc, func(ts int64) string {
			return fmt.Sprintf(`{"listened_at":%d,"track_metadata":{"track_name":"t","artist_name":"Test Band Alpha"}}`, ts)
		})
	}))
	t.Cleanup(srv.Close)
	return srv, &pages
}

// 一周一千多条要翻得完,不能停在 10 页。
func TestListenBrainzDigestCountsPastOneThousand(t *testing.T) {
	srv, _ := lbListensServer(t, 1500)
	stats, err := listenbrainzDigestStats(context.Background(), srv.URL, "u", 0, 1_000_001)
	if err != nil {
		t.Fatal(err)
	}
	if stats.TotalPlays != 1500 || stats.Truncated {
		t.Fatalf("应数全 1500 条且不算截断: total=%d truncated=%v", stats.TotalPlays, stats.Truncated)
	}
	if strings.Contains(digestBody(stats), "以上") {
		t.Error("没截断时不该写「以上」")
	}
}

// 翻到上限还没翻完:标成截断,推送里写明只是一部分。
func TestListenBrainzDigestMarksTruncation(t *testing.T) {
	srv, pages := lbListensServer(t, lbListensMaxPages*lbListensPageSize+500)
	stats, err := listenbrainzDigestStats(context.Background(), srv.URL, "u", 0, 1_000_001)
	if err != nil {
		t.Fatal(err)
	}
	if int(pages.Load()) != lbListensMaxPages || !stats.Truncated {
		t.Fatalf("应在 %d 页处停下并标截断: pages=%d truncated=%v", lbListensMaxPages, pages.Load(), stats.Truncated)
	}
	if !strings.Contains(digestBody(stats), fmt.Sprintf("共播放 %d 次以上", lbListensMaxPages*lbListensPageSize)) {
		t.Errorf("推送里要写明不完整: %q", digestBody(stats))
	}
}

// 只带 max_ts 往回翻、在本地按区间截断:区间外的(早于起点、不早于终点)不算,区间里的一条不漏;翻到早于起点那一页就停。
func TestLBListensInRangeCutsLocallyWithMaxTsOnly(t *testing.T) {
	var desc []int64
	for ts := int64(7000); ts > 0; ts -= 2 {
		desc = append(desc, ts)
	}
	var pages atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		pages.Add(1)
		serveLBListens(w, r, desc, func(ts int64) string {
			return fmt.Sprintf(`{"listened_at":%d,"track_metadata":{"track_name":"t","artist_name":"Test Band Alpha"}}`, ts)
		})
	}))
	t.Cleanup(srv.Close)
	got, truncated, err := lbListensInRange(context.Background(), srv.URL, "u", 1500, 5000)
	if err != nil || truncated {
		t.Fatalf("err=%v truncated=%v", err, truncated)
	}
	if len(got) != 1750 || got[0].ListenedAt != 4998 || got[len(got)-1].ListenedAt != 1500 {
		t.Fatalf("[1500, 5000) 里每两秒一条应有 1750 条、新的在前: n=%d first=%d last=%d", len(got), got[0].ListenedAt, got[len(got)-1].ListenedAt)
	}
	if pages.Load() != 2 {
		t.Errorf("第二页满页、最早一条已早于起点,应翻 2 页就停, got %d", pages.Load())
	}
}
