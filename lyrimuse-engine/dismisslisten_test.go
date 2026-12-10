package main

import (
	"context"
	"reflect"
	"testing"
	"time"
)

func pendingLfmTimes(now time.Time) []int64 {
	pending, _ := pendingBackfillListens(now, "me")
	out := []int64{}
	for _, l := range pending {
		out = append(out, l.UTS)
	}
	return out
}

func pendingLBTimes() []int64 {
	out := []int64{}
	for _, l := range pendingLBBackfillListens() {
		out = append(out, l.UTS)
	}
	return out
}

func countLogLines(kind string) int {
	n := 0
	for _, l := range readListenLog() {
		if l.T == kind {
			n++
		}
	}
	return n
}

// 两种标记各自只挡自己那一边的待补;收听行留着;重复删同一条不多写;日志里没有的不写、不算数。
func TestDismissListenOnlyAffectsThatService(t *testing.T) {
	setUpListenSync(t)
	now := time.Now()
	a, b, c := now.Add(-3*time.Hour).Unix(), now.Add(-2*time.Hour).Unix(), now.Add(-time.Hour).Unix()
	appendListen("", "A", "a", "", a, 200)
	appendListen("", "B", "b", "", b, 200)
	appendListen("", "C", "c", "", c, 200)
	if !reflect.DeepEqual(pendingLfmTimes(now), []int64{a, b, c}) || !reflect.DeepEqual(pendingLBTimes(), []int64{a, b, c}) {
		t.Fatalf("before: lastfm=%v lb=%v", pendingLfmTimes(now), pendingLBTimes())
	}

	if n, err := dismissListens(dismissServiceLastfm, []int64{a, 999}); err != nil || n != 1 {
		t.Fatalf("dismiss lastfm: n=%d err=%v", n, err)
	}
	if got := pendingLfmTimes(now); !reflect.DeepEqual(got, []int64{b, c}) {
		t.Errorf("Last.fm pending after removing a = %v", got)
	}
	if got := pendingLBTimes(); !reflect.DeepEqual(got, []int64{a, b, c}) {
		t.Errorf("removing from Last.fm must not touch ListenBrainz pending: %v", got)
	}

	if n, err := dismissListens(dismissServiceListenBrainz, []int64{b}); err != nil || n != 1 {
		t.Fatalf("dismiss lb: n=%d err=%v", n, err)
	}
	if got := pendingLBTimes(); !reflect.DeepEqual(got, []int64{a, c}) {
		t.Errorf("ListenBrainz pending after removing b = %v", got)
	}
	if got := pendingLfmTimes(now); !reflect.DeepEqual(got, []int64{b, c}) {
		t.Errorf("removing from ListenBrainz must not touch Last.fm pending: %v", got)
	}
	if out := runLBBackfillCLI(context.Background(), lbBackfillTarget{}, true, true); out.Eligible != 2 || len(out.Items) != 2 {
		t.Errorf("dry run after removal: eligible=%d items=%d", out.Eligible, len(out.Items))
	}

	if n, err := dismissListens(dismissServiceLastfm, []int64{a, a}); err != nil || n != 1 {
		t.Fatalf("dismissing again still counts: n=%d err=%v", n, err)
	}
	if countLogLines(listenDismissLastfm) != 1 || countLogLines(listenDismissListenBrainz) != 1 {
		t.Errorf("markers: sd=%d bd=%d, want one each", countLogLines(listenDismissLastfm), countLogLines(listenDismissListenBrainz))
	}
	if countLogLines("l") != 3 {
		t.Errorf("listen lines must stay: %d", countLogLines("l"))
	}
	if _, err := dismissListens("spotify", []int64{c}); err == nil {
		t.Error("unknown service must be refused")
	}
}

// 删的那一边的待重发队列撤掉,另一边的不动。
func TestDismissListenDropsOnlyThatServicesRetryQueue(t *testing.T) {
	setUpListenSync(t)
	now := time.Now()
	a, b := now.Add(-2*time.Hour).Unix(), now.Add(-time.Hour).Unix()
	appendListen("", "A", "a", "", a, 200)
	appendListen("", "B", "b", "", b, 200)
	lfmRetryMu.Lock()
	saveLfmRetryLocked([]lfmRetryItem{{User: "me", Timestamp: a, Artist: "A", Title: "a"}, {User: "me", Timestamp: b, Artist: "B", Title: "b"}})
	lfmRetryMu.Unlock()
	lbRetryMu.Lock()
	saveLBRetryLocked([]lbRetryItem{{ListenedAt: a, Meta: lbTrackMeta{ArtistName: "A", TrackName: "a"}}, {ListenedAt: b, Meta: lbTrackMeta{ArtistName: "B", TrackName: "b"}}})
	lbRetryMu.Unlock()

	if _, err := dismissListens(dismissServiceLastfm, []int64{a}); err != nil {
		t.Fatal(err)
	}
	if got := lfmRetryQueuedTimestamps(); !reflect.DeepEqual(got, []int64{b}) {
		t.Errorf("Last.fm retry queue = %v, want [b]", got)
	}
	if got := lbRetryTimes(); !reflect.DeepEqual(got, []int64{a, b}) {
		t.Errorf("ListenBrainz retry queue must stay: %v", got)
	}

	if _, err := dismissListens(dismissServiceListenBrainz, []int64{b}); err != nil {
		t.Fatal(err)
	}
	if got := lbRetryTimes(); !reflect.DeepEqual(got, []int64{a}) {
		t.Errorf("ListenBrainz retry queue = %v, want [a]", got)
	}
	if got := lfmRetryQueuedTimestamps(); !reflect.DeepEqual(got, []int64{b}) {
		t.Errorf("Last.fm retry queue must stay: %v", got)
	}
}

func lbRetryTimes() []int64 {
	lbRetryMu.Lock()
	defer lbRetryMu.Unlock()
	out := []int64{}
	for _, it := range loadLBRetryLocked() {
		out = append(out, it.ListenedAt)
	}
	return out
}

// 常驻进程这一轮已经把队列读进内存、标记才写下:两边的重发交之前核对标记,不交、移出;没删的照交。
func TestRetryRoundsSkipDismissedListens(t *testing.T) {
	setUpListenSync(t)
	now := time.Now()
	a, b := now.Add(-2*time.Hour).Unix(), now.Add(-time.Hour).Unix()
	appendListen("me", "A", "a", "", a, 200)
	appendListen("me", "B", "b", "", b, 200)
	lfmRetryMu.Lock()
	saveLfmRetryLocked([]lfmRetryItem{{User: "me", Timestamp: a, Artist: "A", Title: "a"}, {User: "me", Timestamp: b, Artist: "B", Title: "b"}})
	lfmRetryMu.Unlock()
	lbRetryMu.Lock()
	saveLBRetryLocked([]lbRetryItem{{ListenedAt: a, Meta: lbTrackMeta{ArtistName: "A", TrackName: "a"}}, {ListenedAt: b, Meta: lbTrackMeta{ArtistName: "B", TrackName: "b"}}})
	lbRetryMu.Unlock()
	for _, mark := range []string{listenDismissLastfm, listenDismissListenBrainz} {
		if err := appendListenLogLine(listenLogLine{T: mark, V: listenLogSchemaVersion, UTS: a}); err != nil {
			t.Fatal(err)
		}
	}

	var lfmSent []int64
	processLfmRetry(context.Background(), now, "me", func(_ context.Context, it lfmRetryItem) error {
		lfmSent = append(lfmSent, it.Timestamp)
		return nil
	}, defaultLfmRetryHooks("me"))
	if !reflect.DeepEqual(lfmSent, []int64{b}) || len(lfmRetryQueuedTimestamps()) != 0 {
		t.Errorf("Last.fm retry sent %v, queue left %v", lfmSent, lfmRetryQueuedTimestamps())
	}

	var lbSent []int64
	processLBRetry(context.Background(), func(_ context.Context, listenedAt int64, _ lbTrackMeta) error {
		lbSent = append(lbSent, listenedAt)
		return nil
	})
	if !reflect.DeepEqual(lbSent, []int64{b}) || len(lbRetryTimes()) != 0 {
		t.Errorf("ListenBrainz retry sent %v, queue left %v", lbSent, lbRetryTimes())
	}
}

// 收听同步两个方向都不把删掉的那条搬回被删的那一边:
// a 已在 Last.fm、从 ListenBrainz 待补里删了 → lfm2lb 不交给 ListenBrainz;
// b 已在 ListenBrainz(别的客户端交的,不靠来源排除)、从 Last.fm 待补里删了 → lb2lfm 不交给 Last.fm。
// 本机日志里没有的 c 照常同步(对照)。
func TestDismissedListenDoesNotSyncBack(t *testing.T) {
	e := setUpListenSync(t)
	a, b, c := syncAt(300), syncAt(400), syncAt(500)
	appendListen("", "A", "a", "", a, 200)
	appendListen("", "B", "b", "", b, 200)
	e.lfm.tracks = []lastfmTrack{{UTS: a, Artist: "A", Title: "a"}, {UTS: c, Artist: "C", Title: "c"}}
	e.lb.add(b, "B", "b", "Pano Scrobbler", "")
	if _, err := dismissListens(dismissServiceListenBrainz, []int64{a}); err != nil {
		t.Fatal(err)
	}
	if _, err := dismissListens(dismissServiceLastfm, []int64{b}); err != nil {
		t.Fatal(err)
	}

	toLB := e.run(listenSyncLFMToLB, false)
	if toLB.Accepted != 1 || len(e.lb.imports) != 1 || len(e.lb.imports[0]) != 1 || int64(e.lb.imports[0][0]["listened_at"].(float64)) != c {
		t.Fatalf("lfm2lb must only send c: %+v imports=%v", toLB, e.lb.imports)
	}
	toLFM := e.run(listenSyncLBToLFM, false)
	if e.lfm.posts != 0 || toLFM.Eligible != 0 {
		t.Fatalf("lb2lfm must not send b back to Last.fm: %+v posts=%d scrobbled=%v", toLFM, e.lfm.posts, e.lfm.scrobbled)
	}
}
