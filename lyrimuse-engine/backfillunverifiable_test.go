package main

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"log"
	"net/http"
	"strings"
	"sync"
	"testing"
	"time"
)

// 隔离核对挑只读 key、记结论;只读请求每把 key 都被拒时核对整轮跳过、同一段只记一条日志;核对不了的隔离收听由
// 用户点「补交」才解除隔离交上去(backfill-lastfm -unverifiable)。

// unverifiableEnv:setUpBackfillRun 之上换一个分得清读写的假 Last.fm。GET(user.getRecentTracks)按 readReply 回,
// 记下每次用的 api_key;POST(track.scrobble)照 acceptAll 收下。内置 key 是 "bk",写入器的 key 是 "key"。
type unverifiableEnv struct {
	*backfillRunEnv
	clock     *time.Time
	mu        sync.Mutex
	readKeys  []string
	readReply func(key string) (int, string)
	logs      *bytes.Buffer
}

func setUpUnverifiable(t *testing.T) *unverifiableEnv {
	t.Helper()
	return setUpUnverifiableReply(t, acceptAll)
}

// setUpUnverifiableReply 同 setUpUnverifiable,POST 按 reply 回(签名同 setUpBackfillRun)。
func setUpUnverifiableReply(t *testing.T, reply func(ts []string) (string, error)) *unverifiableEnv {
	t.Helper()
	base := setUpBackfillRun(t, reply)
	withLfmRetryFile(t)
	resetLastfmKeyState(t)
	clock := useLastfmKeys(t, "bk")
	base.s.user = "me"
	e := &unverifiableEnv{backfillRunEnv: base, clock: clock, logs: &bytes.Buffer{},
		readReply: func(string) (int, string) { return 200, lastfmEmptyRecentBody }}
	post := base.s.hc.Transport
	base.s.hc = &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		if r.Method != http.MethodGet {
			return post.RoundTrip(r)
		}
		key := r.URL.Query().Get("api_key")
		e.mu.Lock()
		e.readKeys = append(e.readKeys, key)
		reply := e.readReply
		e.mu.Unlock()
		status, body := reply(key)
		h := http.Header{}
		h.Set("Content-Type", "application/json")
		return &http.Response{StatusCode: status, Body: io.NopCloser(strings.NewReader(body)), Header: h}, nil
	})}
	prevOut, prevFlags := log.Writer(), log.Flags()
	log.SetOutput(e.logs)
	log.SetFlags(0)
	quarantineCheckPausedUntil.Store(0)
	quarantineOtherAccountLogged.Store(0)
	t.Cleanup(func() {
		log.SetOutput(prevOut)
		log.SetFlags(prevFlags)
		quarantineCheckPausedUntil.Store(0)
		quarantineOtherAccountLogged.Store(0)
	})
	return e
}

func (e *unverifiableEnv) reads() []string {
	e.mu.Lock()
	defer e.mu.Unlock()
	return append([]string(nil), e.readKeys...)
}

func rejectReads(keys ...string) {
	for _, k := range keys {
		noteLastfmKeyVerdict(k, true, &lastfmAPIError{Code: 33, Status: 403})
	}
}

// 只读请求每把 key 都被拒:核对一个请求都不发、隔离照旧,同一段歇着只记一条日志;到点那一轮探一次,被拒就再歇一段、
// 再记一条。
func TestReconcileQuarantinedPausesWhileReadsRejectedEverywhere(t *testing.T) {
	e := setUpUnverifiable(t)
	uts := seedListens(2)
	quarantineAt(uts[0], time.Now().Add(-time.Hour))
	quarantineAt(uts[1], time.Now().Add(-time.Hour))
	rejectReads("key", "bk")

	for range 3 {
		if rec, rel := reconcileQuarantined(context.Background(), e.s, time.Now()); rec != 0 || rel != 0 {
			t.Fatalf("paused: recovered=%d released=%d, want nothing", rec, rel)
		}
	}
	if got := e.reads(); len(got) != 0 {
		t.Fatalf("paused reconcile sent reads %v", got)
	}
	if n := strings.Count(e.logs.String(), "paused until"); n != 1 {
		t.Fatalf("one pause segment should log once, got %d:\n%s", n, e.logs.String())
	}
	if strings.Contains(e.logs.String(), "checking") {
		t.Fatalf("a paused round must not log the check:\n%s", e.logs.String())
	}
	if q := quarantinedBackfillListens(time.Now()); len(q) != 2 {
		t.Fatalf("still quarantined: %+v", q)
	}

	// 到点:两把 key 各探一次(一轮一把),都被拒就再歇一段。
	e.readReply = func(string) (int, string) { return 403, lastfmProRequiredBody }
	*e.clock = e.clock.Add(lastfmKeyRecheck + time.Second)
	for range 3 {
		reconcileQuarantined(context.Background(), e.s, time.Now())
	}
	if got := e.reads(); fmt.Sprint(got) != "[key bk]" {
		t.Fatalf("at the recheck each key is probed once, got %v", got)
	}
	if n := strings.Count(e.logs.String(), "paused until"); n != 2 {
		t.Fatalf("the second pause segment logs once more, got %d:\n%s", n, e.logs.String())
	}
	if strings.Contains(e.logs.String(), "quarantine check stopped") {
		t.Fatalf("a key rejection is a pause, not a failed check:\n%s", e.logs.String())
	}
}

// 自己的 key 只读被拒、内置的能用:核对用内置那把发,结论记进内置那把;内置那把再被拒也记下(下一轮就歇着)。
func TestReconcileQuarantinedUsesTheReadKeyAndNotesVerdicts(t *testing.T) {
	e := setUpUnverifiable(t)
	e.s.catalog = &lastfmCatalogMatcher{apiKey: "own"}
	uts := seedListens(2)
	quarantineAt(uts[0], time.Now().Add(-time.Hour))
	rejectReads("own")

	if _, rel := reconcileQuarantined(context.Background(), e.s, time.Now()); rel != 1 {
		t.Fatalf("checked with the built-in key and released, got released=%d", rel)
	}
	if got := e.reads(); fmt.Sprint(got) != "[bk]" {
		t.Fatalf("read keys = %v, want the built-in one", got)
	}
	if h := readKeysFile(t)[lastfmKeyRoleBuiltin]; h.State != lastfmKeyStateOK || h.Checked != e.clock.Unix() {
		t.Fatalf("built-in verdict = %+v, want ok checked now", h)
	}

	quarantineAt(uts[1], time.Now().Add(-time.Hour))
	e.readReply = func(string) (int, string) { return 403, lastfmProRequiredBody }
	reconcileQuarantined(context.Background(), e.s, time.Now())
	if h := readKeysFile(t)[lastfmKeyRoleBuiltin]; h.State != lastfmKeyStateRejected || h.Error != 33 || h.Status != 403 {
		t.Fatalf("built-in verdict after 403 + 33 = %+v, want rejected", h)
	}
	n := len(e.reads())
	reconcileQuarantined(context.Background(), e.s, time.Now())
	if len(e.reads()) != n {
		t.Fatal("both keys rejected now: the next round must not send")
	}
}

// 别的账号名下的隔离:条数没变不重复记日志。
func TestReconcileQuarantinedLogsOtherAccountsOnlyWhenTheCountChanges(t *testing.T) {
	e := setUpUnverifiable(t)
	uts := seedListens(2)
	quarantineAtAs(uts[0], time.Now().Add(-time.Hour), "someone-else")
	for range 3 {
		reconcileQuarantined(context.Background(), e.s, time.Now())
	}
	if n := strings.Count(e.logs.String(), "not quarantined under the current"); n != 1 {
		t.Fatalf("unchanged count logs once, got %d", n)
	}
	quarantineAtAs(uts[1], time.Now().Add(-time.Hour), "someone-else")
	reconcileQuarantined(context.Background(), e.s, time.Now())
	if n := strings.Count(e.logs.String(), "not quarantined under the current"); n != 2 {
		t.Fatalf("a new count logs again, got %d", n)
	}
}

// 空跑报核对不了的条数:只算当前账号名下的,读得通时为 0。
func TestDryRunReportsUnverifiableQuarantine(t *testing.T) {
	e := setUpUnverifiable(t)
	uts := seedListens(4)
	old := time.Now().Add(-time.Hour)
	quarantineAt(uts[0], old)
	quarantineAt(uts[1], time.Now())
	quarantineAtAs(uts[2], old, "someone-else")

	if out := runBackfill(context.Background(), e.s, true); out.Unverifiable != 0 || out.Eligible != 1 {
		t.Fatalf("reads not rejected: %+v, want unverifiable 0", out)
	}
	rejectReads("key")
	if out := runBackfill(context.Background(), e.s, true); out.Unverifiable != 0 {
		t.Fatalf("own key rejected but the built-in one works: %+v", out)
	}
	rejectReads("bk")
	out := runBackfill(context.Background(), e.s, true)
	if out.Unverifiable != 2 || out.Eligible != 1 {
		t.Fatalf("both keys rejected: %+v, want 2 unverifiable (current account) and 1 pending", out)
	}
	*e.clock = e.clock.Add(lastfmKeyRecheck + time.Second)
	if out := runBackfill(context.Background(), e.s, true); out.Unverifiable != 2 {
		t.Fatalf("past the recheck the verdict is still rejected: %+v", out)
	}
	if out := runBackfill(context.Background(), nil, true); out.Unverifiable != 0 {
		t.Fatalf("not connected: %+v", out)
	}
}

// 点「补交」:只交核对不了的那几条(这一批发送前写 "r"),别的待补收听、别的账号的隔离不动;空跑不写日志、不发请求;
// 读得通时一条都不交。
func TestRunBackfillUnverifiableSubmitsOnlyThoseListens(t *testing.T) {
	e := setUpUnverifiable(t)
	uts := seedListens(4)
	old := time.Now().Add(-time.Hour)
	quarantineAt(uts[0], old)
	quarantineAt(uts[1], old)
	quarantineAtAs(uts[2], old, "someone-else")

	if out := runBackfillUnverifiable(context.Background(), e.s, false); out.Accepted != 0 || len(e.requests()) != 0 {
		t.Fatalf("reads work: nothing to submit, got %+v requests=%d", out, len(e.requests()))
	}

	rejectReads("key", "bk")
	before := len(readListenLog())
	dry := runBackfillUnverifiable(context.Background(), e.s, true)
	if dry.Eligible != 2 || len(dry.Items) != 2 || dry.Items[0].UTS != uts[1] || dry.Items[1].UTS != uts[0] {
		t.Fatalf("dry run lists the two, newest first: %+v", dry)
	}
	if len(readListenLog()) != before || len(e.requests()) != 0 {
		t.Fatal("dry run must not write the listen log or send")
	}

	out := runBackfillUnverifiable(context.Background(), e.s, false)
	if out.Accepted != 2 || out.Quarantined != 0 {
		t.Fatalf("submit: %+v, want both accepted", out)
	}
	reqs := e.requests()
	if len(reqs) != 1 || reqs[0].Get("timestamp[0]") != fmt.Sprint(uts[0]) || reqs[0].Get("timestamp[1]") != fmt.Sprint(uts[1]) || reqs[0].Has("timestamp[2]") {
		t.Fatalf("one batch with exactly the two quarantined listens, got %v", reqs)
	}
	if len(e.reads()) != 0 {
		t.Fatal("no read request while reads are rejected")
	}
	marks := receiptMarks()
	if marks[uts[0]] != "s" || marks[uts[1]] != "s" {
		t.Fatalf("receipts: %v", marks)
	}
	var released []int64
	for _, l := range readListenLog() {
		if l.T == "r" {
			released = append(released, l.UTS)
		}
	}
	if fmt.Sprint(released) != fmt.Sprint(uts[:2]) {
		t.Fatalf("released lines = %v, want %v", released, uts[:2])
	}
	if pending, _ := pendingBackfillListens(time.Now(), "me"); len(pending) != 1 || pending[0].UTS != uts[3] {
		t.Fatalf("the ordinary pending listen stays for the normal backfill: %+v", pending)
	}
	if q := quarantinedBackfillListens(time.Now()); len(q) != 1 || q[0].line.UTS != uts[2] {
		t.Fatalf("the other account's quarantine stays: %+v", q)
	}
	if out := runBackfill(context.Background(), e.s, true); out.Unverifiable != 0 {
		t.Fatalf("nothing left to submit: %+v", out)
	}
}

// unverifiableSeed:n 条当前账号名下、隔离了一小时的收听,只读请求两把 key 都被拒。
func unverifiableSeed(n int) []int64 {
	uts := seedListens(n)
	for _, u := range uts {
		quarantineAt(u, time.Now().Add(-time.Hour))
	}
	rejectReads("key", "bk")
	return uts
}

func releasedLines() map[int64]int {
	out := map[int64]int{}
	for _, l := range readListenLog() {
		if l.T == "r" {
			out[l.UTS]++
		}
	}
	return out
}

// 点「补交」撞上限流(确定没落库):这一批写回隔离,「N 条收听状态未知」那行照旧在,不混进普通待补清单。
func TestRunBackfillUnverifiableRefusedKeepsThemQuarantined(t *testing.T) {
	for _, code := range []int{29, 9} {
		t.Run(fmt.Sprint(code), func(t *testing.T) {
			e := setUpUnverifiableReply(t, func([]string) (string, error) {
				return fmt.Sprintf(`{"error":%d,"message":"refused"}`, code), nil
			})
			uts := unverifiableSeed(2)

			out := runBackfillUnverifiable(context.Background(), e.s, false)
			if out.Accepted != 0 || out.Quarantined != 0 || !strings.Contains(out.AbortedReason, fmt.Sprint(code)) {
				t.Fatalf("outcome %+v, want an abort on error %d", out, code)
			}
			if len(e.requests()) != 1 {
				t.Fatalf("one batch sent, got %d", len(e.requests()))
			}
			if q := quarantinedBackfillListens(time.Now()); len(q) != 2 || q[0].line.UTS != uts[0] || !strings.EqualFold(q[0].account, "me") {
				t.Fatalf("both quarantined again under the account: %+v", q)
			}
			if pending, _ := pendingBackfillListens(time.Now(), "me"); len(pending) != 0 {
				t.Fatalf("they must not become ordinary pending listens: %+v", pending)
			}
			if dry := runBackfill(context.Background(), e.s, true); dry.Unverifiable != 2 || dry.Eligible != 0 {
				t.Fatalf("the unverifiable row stays: %+v", dry)
			}
		})
	}
}

// 发送之前总时限就到了(请求没离开本机):放出来的写回隔离,一个请求都不发。
func TestRunBackfillUnverifiableCancelledBeforeSendingKeepsThemQuarantined(t *testing.T) {
	e := setUpUnverifiable(t)
	unverifiableSeed(2)
	ctx, cancel := context.WithCancel(context.Background())
	cancel()

	out := runBackfillUnverifiable(ctx, e.s, false)
	if out.Accepted != 0 || out.AbortedReason == "" || len(e.requests()) != 0 {
		t.Fatalf("outcome %+v requests=%d, want an abort without sending", out, len(e.requests()))
	}
	if q := quarantinedBackfillListens(time.Now()); len(q) != 2 {
		t.Fatalf("still quarantined: %+v", q)
	}
	if dry := runBackfill(context.Background(), e.s, true); dry.Unverifiable != 2 || dry.Eligible != 0 {
		t.Fatalf("after the abort: %+v", dry)
	}
}

// 批间被取消:没轮到的批次从没放过,照旧隔离;交掉的那一批记回执。
func TestRunBackfillUnverifiableCancelledBetweenBatchesNeverReleasesTheRest(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	e := setUpUnverifiableReply(t, func(ts []string) (string, error) {
		cancel()
		return acceptAll(ts)
	})
	uts := unverifiableSeed(backfillBatchSize + 1)

	out := runBackfillUnverifiable(ctx, e.s, false)
	if out.Accepted != backfillBatchSize || out.AbortedReason != "cancelled" {
		t.Fatalf("outcome %+v, want the first batch accepted then cancelled", out)
	}
	last := uts[backfillBatchSize]
	if releasedLines()[last] != 0 {
		t.Fatal("the second batch must not be released before it is sent")
	}
	if q := quarantinedBackfillListens(time.Now()); len(q) != 1 || q[0].line.UTS != last {
		t.Fatalf("the rest stays quarantined: %+v", q)
	}
}

// 常驻进程在两批之间核对完、放出并排进重发队列的那一条,补交这边不再交(反过来见下一个用例)。
func TestRunBackfillUnverifiableSkipsWhatTheDaemonReleased(t *testing.T) {
	var uts []int64
	var once sync.Once
	e := setUpUnverifiableReply(t, func(ts []string) (string, error) {
		once.Do(func() {
			last := uts[backfillBatchSize]
			ok, err := releaseQuarantined(last, func() {
				enqueueLastfmRetry(lfmRetryItem{User: "me", Timestamp: last, Artist: "Artist", Title: "Song"})
			})
			if !ok || err != nil {
				panic(fmt.Sprintf("daemon release: %v %v", ok, err))
			}
		})
		return acceptAll(ts)
	})
	uts = unverifiableSeed(backfillBatchSize + 1)

	out := runBackfillUnverifiable(context.Background(), e.s, false)
	if out.Accepted != backfillBatchSize || out.AbortedReason != "" {
		t.Fatalf("outcome %+v", out)
	}
	last := uts[backfillBatchSize]
	for _, r := range e.requests() {
		for i := 0; r.Has(fmt.Sprintf("timestamp[%d]", i)); i++ {
			if r.Get(fmt.Sprintf("timestamp[%d]", i)) == fmt.Sprint(last) {
				t.Fatal("the listen the daemon released and queued was submitted here too")
			}
		}
	}
	if releasedLines()[last] != 1 {
		t.Fatalf("released once, got %d", releasedLines()[last])
	}
	if q := lfmRetryQueuedTimestamps(); len(q) != 1 || q[0] != last {
		t.Fatalf("left to the daemon's resend queue: %v", q)
	}
}

// 常驻进程核对这一两秒里,补交子命令已经把这一条放出去交了:核对查不到也不再入队、不再写 "r"。
func TestReconcileQuarantinedSkipsWhatTheBackfillReleased(t *testing.T) {
	e := setUpUnverifiable(t)
	uts := seedListens(1)
	quarantineAt(uts[0], time.Now().Add(-time.Hour))
	e.readReply = func(string) (int, string) {
		if ok, err := releaseQuarantined(uts[0], nil); !ok || err != nil {
			panic(fmt.Sprintf("backfill release: %v %v", ok, err))
		}
		return 200, lastfmEmptyRecentBody
	}

	if _, rel := reconcileQuarantined(context.Background(), e.s, time.Now()); rel != 0 {
		t.Fatalf("released=%d, want 0", rel)
	}
	if q := lfmRetryQueuedTimestamps(); len(q) != 0 {
		t.Fatalf("must not queue a listen the backfill is submitting: %v", q)
	}
	if releasedLines()[uts[0]] != 1 {
		t.Fatalf("one release line, got %d", releasedLines()[uts[0]])
	}
}

// 补交途中只读接口恢复了(常驻进程探通、记下结论):剩下的批次不放,留给常驻进程核对。
func TestRunBackfillUnverifiableStopsReleasingWhenReadsWorkAgain(t *testing.T) {
	var once sync.Once
	e := setUpUnverifiableReply(t, func(ts []string) (string, error) {
		once.Do(func() { noteLastfmKeyVerdict("bk", false, nil) })
		return acceptAll(ts)
	})
	uts := unverifiableSeed(backfillBatchSize + 1)

	out := runBackfillUnverifiable(context.Background(), e.s, false)
	if out.Accepted != backfillBatchSize || len(e.requests()) != 1 || out.LeftToCheck != 1 || out.AbortedReason != "" {
		t.Fatalf("outcome %+v requests=%d, want only the first batch and 1 left to the automatic check", out, len(e.requests()))
	}
	if q := quarantinedBackfillListens(time.Now()); len(q) != 1 || q[0].line.UTS != uts[backfillBatchSize] {
		t.Fatalf("the rest stays quarantined for the daemon: %+v", q)
	}
}

// releaseQuarantined:同一条只放一次;已有回执的不放;before 只在真放的那次跑。
func TestReleaseQuarantinedReleasesOnce(t *testing.T) {
	setUpUnverifiable(t)
	uts := seedListens(2)
	quarantineAt(uts[0], time.Now())
	ran := 0
	if ok, err := releaseQuarantined(uts[0], func() { ran++ }); !ok || err != nil || ran != 1 {
		t.Fatalf("first release: ok=%v err=%v ran=%d", ok, err, ran)
	}
	if ok, _ := releaseQuarantined(uts[0], func() { ran++ }); ok || ran != 1 {
		t.Fatalf("second release must be a no-op: ok=%v ran=%d", ok, ran)
	}
	if ok, _ := releaseQuarantined(uts[1], nil); ok {
		t.Fatal("never quarantined: nothing to release")
	}
	quarantineAt(uts[1], time.Now())
	markBackfilled(uts[1])
	if ok, _ := releaseQuarantined(uts[1], nil); ok {
		t.Fatal("already has a receipt: nothing to release")
	}
}

// 隔离着、同时还排在常驻进程重发队列里(重发一轮撞上结果不明时先写 "q"、轮末才移出队列的那段时间):点「仍然补交」
// 不放它、不交它;轮末移出队列后它照旧隔离、照旧算核对不了,不变成普通待补。
func TestRunBackfillUnverifiableLeavesQueuedListensQuarantined(t *testing.T) {
	e := setUpUnverifiable(t)
	uts := unverifiableSeed(2)
	enqueueLastfmRetry(lfmRetryItem{User: "me", Timestamp: uts[0], Artist: "Artist", Title: "Song 0"})

	out := runBackfillUnverifiable(context.Background(), e.s, false)
	if out.Accepted != 1 || out.AbortedReason != "" {
		t.Fatalf("outcome %+v, want only the listen that is not queued accepted", out)
	}
	if r := releasedLines(); r[uts[0]] != 0 || r[uts[1]] != 1 {
		t.Fatalf("released lines %v: the queued one must not be released", r)
	}
	dropLfmRetryTimestamps(map[int64]bool{uts[0]: true})
	if q := quarantinedBackfillListens(time.Now()); len(q) != 1 || q[0].line.UTS != uts[0] {
		t.Fatalf("after the retry round drops it, it stays quarantined: %+v", q)
	}
	if pending, _ := pendingBackfillListens(time.Now(), "me"); len(pending) != 0 {
		t.Fatalf("it must not become an ordinary pending listen: %+v", pending)
	}
	if dry := runBackfill(context.Background(), e.s, true); dry.Unverifiable != 1 {
		t.Fatalf("still listed as unverifiable: %+v", dry)
	}
}

// 「仍然补交」这一批结果不明(Last.fm 回 11 / 16、超时):整批重新隔离在当前账号名下,照旧算核对不了。
func TestRunBackfillUnverifiableUnknownResultQuarantinesAgain(t *testing.T) {
	for name, reply := range map[string]func([]string) (string, error){
		"11":      func([]string) (string, error) { return `{"error":11,"message":"Service Offline"}`, nil },
		"16":      func([]string) (string, error) { return `{"error":16,"message":"temporarily unavailable"}`, nil },
		"timeout": func([]string) (string, error) { return "", context.DeadlineExceeded },
	} {
		t.Run(name, func(t *testing.T) {
			e := setUpUnverifiableReply(t, reply)
			uts := unverifiableSeed(2)

			out := runBackfillUnverifiable(context.Background(), e.s, false)
			if out.Accepted != 0 || out.Quarantined != 2 || out.AbortedReason == "" || len(e.requests()) != 1 {
				t.Fatalf("outcome %+v requests=%d, want the batch sent once and quarantined", out, len(e.requests()))
			}
			if q := quarantinedBackfillListens(time.Now()); len(q) != 2 || q[0].line.UTS != uts[0] || !strings.EqualFold(q[1].account, "me") {
				t.Fatalf("both quarantined again under the account: %+v", q)
			}
			if dry := runBackfill(context.Background(), e.s, true); dry.Unverifiable != 2 || dry.Eligible != 0 {
				t.Fatalf("the unverifiable row stays: %+v", dry)
			}
		})
	}
}
