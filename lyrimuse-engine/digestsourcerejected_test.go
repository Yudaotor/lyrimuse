package main

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"testing"
	"time"
)

// 报告来源:跟随档在 Last.fm 读接口每把 key 都被拒时改用 ListenBrainz,手选 Last.fm 的不换。见 15 章决策 162。
func TestResolveDigestSourceLastfmReadability(t *testing.T) {
	for _, c := range []struct {
		pref              string
		lfm, readable, lb bool
		want              string
	}{
		{"", true, true, true, digestSourceLastfm},
		{"", true, false, true, digestSourceListenBrainz},
		{"", true, false, false, digestSourceLastfm},
		{"", false, false, true, digestSourceListenBrainz},
		{"", false, false, false, ""},
		{digestSourceLastfm, true, false, true, digestSourceLastfm},
		{digestSourceLastfm, false, false, true, digestSourceListenBrainz},
		{digestSourceListenBrainz, true, true, true, digestSourceListenBrainz},
		{digestSourceListenBrainz, true, false, false, digestSourceLastfm},
	} {
		if got := resolveDigestSource(c.pref, c.lfm, c.readable, c.lb); got != c.want {
			t.Errorf("resolveDigestSource(%q, lastfm=%v readable=%v lb=%v) = %q, want %q", c.pref, c.lfm, c.readable, c.lb, got, c.want)
		}
	}
}

func bothAccountsConfig() *config {
	return &config{LastfmUser: "someone", LastfmAPIKey: "read-key", User: "u", Token: "tok"}
}

func rejectLastfmRead(key string) {
	noteLastfmKeyVerdict(key, true, &lastfmAPIError{Code: 33, Status: http.StatusForbidden, Message: "Pro Required"})
}

// 只有一把 key 被拒(另一把还能读)不算读不通;每把都被拒才换。
func TestDigestSourceForOwnKeyStillReadable(t *testing.T) {
	useLastfmKeys(t, "bk")
	rejectLastfmRead("bk")
	if got := digestSourceFor(bothAccountsConfig(), ""); got != digestSourceLastfm {
		t.Fatalf("内置 key 被拒、自己的还没结论:仍是 Last.fm, got %q", got)
	}
}

func TestDigestSourceForFollowsKeyVerdicts(t *testing.T) {
	useLastfmKeys(t, "bk")
	cfg := bothAccountsConfig()
	if got := digestSourceFor(cfg, ""); got != digestSourceLastfm {
		t.Fatalf("还没有结论:跟随 Last.fm, got %q", got)
	}
	rejectLastfmRead("read-key")
	if got := digestSourceFor(cfg, ""); got != digestSourceLastfm {
		t.Fatalf("自己的 key 被拒、内置的还没结论:仍是 Last.fm, got %q", got)
	}
	rejectLastfmRead("bk")
	if got := digestSourceFor(cfg, ""); got != digestSourceListenBrainz {
		t.Fatalf("两把都被拒:跟随档改用 ListenBrainz, got %q", got)
	}
	if got := digestSourceFor(cfg, digestSourceLastfm); got != digestSourceLastfm {
		t.Fatalf("手选 Last.fm 不换, got %q", got)
	}
	lfmOnly := &config{LastfmUser: "someone", LastfmAPIKey: "read-key"}
	if got := digestSourceFor(lfmOnly, ""); got != digestSourceLastfm {
		t.Fatalf("没配 ListenBrainz:还是 Last.fm, got %q", got)
	}
	noteLastfmKeyVerdict("bk", false, nil)
	if got := digestSourceFor(cfg, ""); got != digestSourceLastfm {
		t.Fatalf("内置 key 读通了:回到 Last.fm, got %q", got)
	}
}

// lbDayListensServer:ListenBrainz 收听记录接口,按文档语义回 ts 里那几条。
func lbDayListensServer(t *testing.T, ts ...int64) *httptest.Server {
	t.Helper()
	desc := append([]int64(nil), ts...)
	sort.Slice(desc, func(i, j int) bool { return desc[i] > desc[j] })
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !strings.Contains(r.URL.Path, "/listens") {
			http.NotFound(w, r)
			return
		}
		serveLBListens(w, r, desc, func(v int64) string {
			return fmt.Sprintf(`{"listened_at":%d,"track_metadata":{"track_name":"t%d","artist_name":"Test Band Alpha"}}`, v, v)
		})
	}))
	t.Cleanup(srv.Close)
	return srv
}

// 日报、月报、年报:跟随档、两把 key 都被拒时从 ListenBrainz 取数推出去,不发 Last.fm 读请求;手选 Last.fm 的照旧走 Last.fm、推不出去。
func TestFollowDigestsUseListenBrainzWhenLastfmReadsRejected(t *testing.T) {
	setUp := func(t *testing.T, flags featureFlags) *fakeLastfmRead {
		useDigestFeatures(t, flags)
		f := useFakeLastfmRead(t, chartRoutes())
		useLastfmKeys(t, "bk")
		rejectLastfmRead("read-key")
		rejectLastfmRead("bk")
		return f
	}
	t.Run("日报", func(t *testing.T) {
		for _, pref := range []string{"", digestSourceLastfm} {
			flags := pushAtClock(22 * 60)
			flags.DailyDigest, flags.DailyDigestSource = true, pref
			f := setUp(t, flags)
			night := time.Date(2026, 9, 25, 22, 30, 0, 0, time.Local)
			midnight := time.Date(2026, 9, 25, 0, 0, 0, 0, time.Local).Unix()
			lbSrv := lbDayListensServer(t, midnight+3600, midnight+7200, midnight+10800)
			sink, n, last := pushSink(t)
			p := &poller{dailyState: dailyDigestState{path: filepath.Join(t.TempDir(), "daily.json")}}
			env := digestEnv{ctx: context.Background(), cfg: bothAccountsConfig(), lbRoot: lbSrv.URL,
				alerter: newAlerter(platformBark, sink.URL, "", "", "")}
			p.dailyDigest(night, env)
			if pref == "" {
				if *n != 1 || !strings.Contains(*last, "今日听歌报告") || p.dailyState.load() != "2026-09-25" || f.count() != 0 {
					t.Fatalf("跟随:从 ListenBrainz 推一次: pushes=%d state=%q lastfm=%d body=%s", *n, p.dailyState.load(), f.count(), *last)
				}
			} else if *n != 0 || p.dailyState.load() != "" {
				t.Fatalf("手选 Last.fm 不换: pushes=%d state=%q", *n, p.dailyState.load())
			}
		}
	})
	for _, c := range []struct {
		name  string
		kind  calendarDigestKind
		now   time.Time
		from  int64
		state string
		title string
	}{
		{"月报", calendarDigestMonthly, time.Date(2026, 9, 2, 10, 0, 0, 0, time.Local), time.Date(2026, 8, 1, 0, 0, 0, 0, time.UTC).Unix(), "2026-08", "8 月听歌小结"},
		{"年报", calendarDigestYearly, time.Date(2027, 1, 2, 10, 0, 0, 0, time.Local), time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC).Unix(), "2026", "2026 年度听歌小结"},
	} {
		t.Run(c.name, func(t *testing.T) {
			for _, pref := range []string{"", digestSourceLastfm} {
				f := setUp(t, featureFlags{})
				lbSrv := lbPeriodListensServer(t, c.from)
				sink, n, last := pushSink(t)
				p := lbOnlyPoller(lbSrv.URL, sink.URL, filepath.Join(t.TempDir(), "run.json"))
				p.cfg = bothAccountsConfig()
				p.calendarDigest(c.now, p.digestEnvSnapshot(), c.kind, &p.monthlyRun, true, pref)
				if pref == "" {
					if *n != 1 || !strings.Contains(*last, c.title) || p.monthlyRun.state.load() != c.state || f.count() != 0 {
						t.Fatalf("跟随:从 ListenBrainz 推一次: pushes=%d state=%q lastfm=%d body=%s", *n, p.monthlyRun.state.load(), f.count(), *last)
					}
				} else if *n != 0 || p.monthlyRun.state.load() != "" {
					t.Fatalf("手选 Last.fm 不换: pushes=%d state=%q", *n, p.monthlyRun.state.load())
				}
			}
		})
	}
}

// 推送预览:手选 Last.fm、读接口每把 key 都被拒时,取不到数的原因报「要 Pro」,不报网络;没被拒的取数出错仍报 fetch。
func TestDigestPreviewReasonLastfmRejected(t *testing.T) {
	now := time.Date(2026, 10, 21, 23, 5, 0, 0, time.Local)
	for _, rejected := range []bool{true, false} {
		useDigestFeatures(t, featureFlags{DailyDigestSource: digestSourceLastfm, WeeklyDigestSource: digestSourceLastfm})
		clearDigestPreviewCache(t)
		useFakeLastfmRead(t, map[string]string{})
		useLastfmKeys(t, "bk")
		if rejected {
			rejectLastfmRead("read-key")
			rejectLastfmRead("bk")
		}
		want := digestPreviewFetch
		if rejected {
			want = digestPreviewLastfmRejected
		}
		for _, kind := range []string{"daily", "weekly"} {
			if res := computeDigestPreview(context.Background(), bothAccountsConfig(), kind, now); res.OK || res.Reason != want {
				t.Errorf("rejected=%v %s: %+v, want reason %q", rejected, kind, res, want)
			}
		}
	}
}

// 「测一下」推示例时带上原因,同预览:读接口每把 key 都被拒报「要 Pro」,没被拒的取数出错报 fetch;取到了不带原因。
func TestNotifyTestSampleReasonLastfmRejected(t *testing.T) {
	now := time.Date(2026, 10, 21, 23, 5, 0, 0, time.Local)
	cfgPath := filepath.Join(t.TempDir(), "config.json")
	if err := os.WriteFile(cfgPath, []byte("{}"), 0o600); err != nil {
		t.Fatal(err)
	}
	setLiveConfig(cfgPath, bothAccountsConfig())
	t.Cleanup(func() { setLiveConfig("", nil) })
	for _, rejected := range []bool{true, false} {
		useDigestFeatures(t, featureFlags{DailyDigestSource: digestSourceLastfm})
		clearDigestPreviewCache(t)
		useFakeLastfmRead(t, map[string]string{})
		useLastfmKeys(t, "bk")
		want := digestPreviewFetch
		if rejected {
			rejectLastfmRead("read-key")
			rejectLastfmRead("bk")
			want = digestPreviewLastfmRejected
		}
		if _, sample, reason := notifyTestMessage(now, 5*time.Second); !sample || reason != want {
			t.Errorf("rejected=%v: sample=%v reason=%q, want %q", rejected, sample, reason, want)
		}
	}
}
