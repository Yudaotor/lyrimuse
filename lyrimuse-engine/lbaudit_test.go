package main

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"testing"
)

// ListenBrainz 整块审查(2026-12)补的守卫:后台补发只认真交出去的、重发送达补记 "b"、续接撤销 "bn"、提交不改调用方的 map、
// 镜像失败留痕带播放器、补交时长跟实时同一算法、批量别名重查有预算、互相同步的连播 Spotify 和暂停。

func withListenLogFile(t *testing.T) {
	t.Helper()
	saved := listenLogPath
	listenLogPath = filepath.Join(t.TempDir(), "listens.jsonl")
	t.Cleanup(func() { listenLogPath = saved })
}

// 没令牌、-dry-run 时 submit 返回 nil(实时那一路当「这条路不存在」);后台补发必须当瞬时失败,不然一轮里中途断开账号剩下的全丢。
func TestLBSubmitDeliveredTreatsNotSentAsTransient(t *testing.T) {
	resetLiveConfigForTest(t)
	meta := lbTrackMeta{ArtistName: "A", TrackName: "T", AdditionalInfo: map[string]any{}}
	noToken := &lbClient{root: "http://127.0.0.1:1", hc: http.DefaultClient}
	if err := lbSubmitDelivered(context.Background(), noToken, 100, meta); !errors.Is(err, errLBNotSent) || errors.Is(err, errListenRejected) {
		t.Fatalf("没令牌应报 errLBNotSent(不算拒收),got %v", err)
	}
	dry := &lbClient{root: "http://127.0.0.1:1", token: "t", hc: http.DefaultClient, dryRun: true}
	if err := lbSubmitDelivered(context.Background(), dry, 100, meta); !errors.Is(err, errLBNotSent) {
		t.Fatalf("dry-run 应报 errLBNotSent,got %v", err)
	}
	withLBRetryFile(t)
	enqueueLBRetry(100, meta)
	if sent := processLBRetry(context.Background(), func(ctx context.Context, at int64, m lbTrackMeta) error {
		return lbSubmitDelivered(ctx, noToken, at, m)
	}); sent != 0 {
		t.Fatalf("没交出去不算送达,sent=%d", sent)
	}
	lbRetryMu.Lock()
	n := len(loadLBRetryLocked())
	lbRetryMu.Unlock()
	if n != 1 {
		t.Fatalf("没交出去的那条要留在队列里,剩 %d 条", n)
	}
}

// 重发送达的、本地收听日志里记过的补一行 "b",不再挂在 ListenBrainz 待补清单上;日志里没有的不凭空写。
func TestLBRetryDeliveredMarksListenLog(t *testing.T) {
	withListenLogFile(t)
	withLBRetryFile(t)
	appendListen("", "A", "T", "", 100, 200)
	enqueueLBRetry(100, lbTrackMeta{ArtistName: "A", TrackName: "T"})
	enqueueLBRetry(999, lbTrackMeta{ArtistName: "B", TrackName: "U"})
	if sent := processLBRetry(context.Background(), func(context.Context, int64, lbTrackMeta) error { return nil }); sent != 2 {
		t.Fatalf("两条都应送达,sent=%d", sent)
	}
	f := foldListenLog(readListenLog())
	if !f.lbDone[100] {
		t.Fatal("重发送达的那条应记成 ListenBrainz 已有")
	}
	if _, ok := f.listens[999]; ok || f.lbDone[999] {
		t.Fatal("日志里没有的那条不该凭空写行")
	}
}

// 会话结束时记过 "bn"、又被 null-glitch 续接回来:记一行 "bnc" 撤销,补交不再把它当没到点。
func TestRevokeLBNotDueOnResume(t *testing.T) {
	withListenLogFile(t)
	appendListen("", "A", "T", "", 100, 200)
	s := &playSession{lbPending: &pendingLBListen{startedAt: 100}}
	noteLBNotDue(s)
	if f := foldListenLog(readListenLog()); !f.lbNotDue[100] || !s.lbNotDueNoted {
		t.Fatal("结束时没到点应记 bn")
	}
	revokeLBNotDue(s)
	if f := foldListenLog(readListenLog()); f.lbNotDue[100] || s.lbNotDueNoted {
		t.Fatal("续接回来应撤销 bn")
	}
	revokeLBNotDue(s)
	noteLBNotDue(s)
	if f := foldListenLog(readListenLog()); !f.lbNotDue[100] {
		t.Fatal("撤销之后再结束没到点,照样记 bn")
	}
	none := &playSession{lbPending: &pendingLBListen{startedAt: 200}}
	revokeLBNotDue(none)
	for _, l := range readListenLog() {
		if l.UTS == 200 {
			t.Fatal("没记过 bn 的会话不写撤销行")
		}
	}
}

// submit 剥歌词、换来源名都在拷贝上做,不改调用方手里那张 map(退出兜底时同一份 meta 可能两处同时在用)。
func TestLBSubmitDoesNotMutateCallerAdditionalInfo(t *testing.T) {
	resetLiveConfigForTest(t)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Write([]byte(`{"status":"ok"}`))
	}))
	t.Cleanup(srv.Close)
	c := &lbClient{root: srv.URL, token: "good", hc: srv.Client()}
	info := map[string]any{"lyrics": "x", "lyrics_yrc": "y", "media_player": "Music"}
	if err := c.submit(context.Background(), "single", 1790000000, lbTrackMeta{ArtistName: "A", TrackName: "T", AdditionalInfo: info}); err != nil {
		t.Fatal(err)
	}
	if len(info) != 3 || info["lyrics"] != "x" {
		t.Fatalf("调用方的 map 被改了: %+v", info)
	}
}

// 镜像失败留痕的那一行带播放器:补交 ListenBrainz 按它判「不提交到 ListenBrainz」的播放器。
func TestRecordFailedMirrorKeepsPlayer(t *testing.T) {
	withListenLogFile(t)
	recordFailedMirrorFrom(errors.New("boom"), "me", "com.spotify.client", "A", "T", "", 100, 200)
	found := false
	for _, l := range readListenLog() {
		if l.T == "l" && l.UTS == 100 {
			found = true
			if l.P != "com.spotify.client" {
				t.Fatalf("留痕行应带播放器,got %q", l.P)
			}
		}
	}
	if !found {
		t.Fatal("没写留痕行")
	}
}

// 补交的 duration_ms 跟实时提交同一算法(截断):时长进 msid,差 1 毫秒服务端就认不出是同一条。
func TestLBImportDurationTruncatesLikeLiveSubmit(t *testing.T) {
	got := lbImportMeta(listenLogLine{AR: "A", TI: "T", DUR: 212.0005}).AdditionalInfo["duration_ms"]
	if got != int64(212000) {
		t.Fatalf("duration_ms 应截断成 212000,got %v", got)
	}
}

// 批量别名重查有预算:用完了按原结论交回,不再联网。
func TestLBBatchAliasRetryRespectsBudget(t *testing.T) {
	saved := lbBatchAliasBudget.Load()
	t.Cleanup(func() { lbBatchAliasBudget.Store(saved) })
	lbBatchAliasBudget.Store(0)
	orig := lbMBMatch{RecordingName: "orig"}
	got := lbBatchAliasRetry(context.Background(), http.DefaultClient, "http://127.0.0.1:1", "t", lbLookupQuery{}, orig)
	if got.RecordingName != "orig" {
		t.Fatalf("没预算应交回原结论,got %+v", got)
	}
}

// 连播的几首 Spotify(按播完时刻记)正好落在对面下一首的开始时刻上:先按曲名同族按曲长配到它自己,不被同一秒档错配给下一首,
// 连播段最后那首也不会被当成只在一边。
func TestListenSyncBackToBackSpotifyMatchesOwnTrack(t *testing.T) {
	t0 := syncAt(600)
	songs := []struct {
		title string
		dur   int64
	}{{"Alpha", 200}, {"Bravo", 180}, {"Charlie", 240}}
	var lb, lfm []syncListen
	at := t0
	for _, s := range songs {
		lfm = append(lfm, syncListen{UTS: at, Artist: "Band", Title: s.title})
		at += s.dur
		lb = append(lb, syncListen{UTS: at, Artist: "Band", Title: s.title, Client: "listenbrainz", Service: "spotify.com", DurationMs: s.dur * 1000})
	}
	if p := planLB2LFM(lb, lfm, listenSyncExclusions{}); len(p.Send) != 0 || p.MatchedEnd != 3 || p.MatchedExact != 0 {
		t.Fatalf("lb2lfm: 三首都应按曲长配到自己: send=%v end=%d exact=%d", sentTimes(p), p.MatchedEnd, p.MatchedExact)
	}
	if p := planLFM2LB(lfm, lb, listenSyncExclusions{}); len(p.Send) != 0 || p.MatchedEnd != 3 || p.MatchedExact != 0 {
		t.Fatalf("lfm2lb: 三首都应按曲长配到自己: send=%v end=%d exact=%d", sentTimes(p), p.MatchedEnd, p.MatchedExact)
	}
}

// 中途暂停过:播完时刻减曲长比真正开始晚一段暂停时长。曲名同族的放宽到 listenSyncEndShiftPause;别的歌不放宽。
func TestListenSyncEndShiftToleratesPauseForSameTitle(t *testing.T) {
	start := syncAt(600)
	lfm := syncListen{UTS: start, Artist: "Band", Title: "Alpha"}
	paused := syncListen{UTS: start + 200 + 300, Artist: "Band", Title: "Alpha", Client: "listenbrainz", Service: "spotify.com", DurationMs: 200_000}
	if p := planLB2LFM([]syncListen{paused}, []syncListen{lfm}, listenSyncExclusions{}); len(p.Send) != 0 || p.MatchedEnd != 1 {
		t.Fatalf("lb2lfm: 暂停 5 分钟的同一首应配上: send=%v end=%d", sentTimes(p), p.MatchedEnd)
	}
	if p := planLFM2LB([]syncListen{lfm}, []syncListen{paused}, listenSyncExclusions{}); len(p.Send) != 0 || p.MatchedEnd != 1 {
		t.Fatalf("lfm2lb: 暂停 5 分钟的同一首应配上: send=%v end=%d", sentTimes(p), p.MatchedEnd)
	}
	other := paused
	other.Title = "Bravo"
	if p := planLB2LFM([]syncListen{other}, []syncListen{lfm}, listenSyncExclusions{}); len(p.Send) != 1 {
		t.Fatal("只是同一歌手的另一首不放宽暂停容差")
	}
}

// Last.fm 往前补读多远:按读到的按播完时刻记的最长那首加暂停容差,至少 listenSyncEndShiftLookback,至多 listenSyncEndShiftMaxLookback。
func TestListenSyncEndShiftReach(t *testing.T) {
	since := int64(1_000_000)
	sp := func(at, durSec int64) syncListen {
		return syncListen{UTS: at, Client: "listenbrainz", Service: "spotify.com", DurationMs: durSec * 1000}
	}
	cases := []struct {
		name string
		lb   []syncListen
		want int64
	}{
		{"没有按播完时刻记的", []syncListen{{UTS: since + 10, Client: "Pano Scrobbler", DurationMs: 3_600_000}}, listenSyncEndShiftLookback},
		{"短歌加暂停容差", []syncListen{sp(since+10, 200)}, 200 + listenSyncEndShiftPause},
		{"半小时那首", []syncListen{sp(since+10, 1800)}, 1800 + listenSyncEndShiftPause},
		{"五小时封顶", []syncListen{sp(since+10, 5*3600)}, listenSyncEndShiftMaxLookback},
		{"窗口前的不算", []syncListen{sp(since-10, 1800)}, listenSyncEndShiftLookback},
	}
	for _, c := range cases {
		if got := listenSyncEndShiftReach(c.lb, since); got != c.want {
			t.Errorf("%s: got %d want %d", c.name, got, c.want)
		}
	}
}
