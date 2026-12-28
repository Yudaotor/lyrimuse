package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// 结果不明的 ListenBrainz 提交,重发时用第一次发出去的那份写法(lbsentpayload.go)。

// msidLBServer 是按真 ListenBrainz 去重的假服务器:同一秒、同一个 msid 只存一条,msid 由曲名、歌手、专辑、音轨号、时长算出
// (不分大小写),任一项不同就是另一条。failures 里排着的提交按顺序不正常应答,排完照常回 200。
type msidLBServer struct {
	mu       sync.Mutex
	stored   []string
	failures []lbFailure
	onSubmit func() // 请求到了、还没处理时调
	onStored func() // 存好了、还没回时调
}

type lbFailure int

const (
	lbStoreThenDrop lbFailure = iota // 收下存好,回执没送到(连接断开)
	lbStoreThen502                   // 收下存好,网关回 502
	lbRefuse429                      // 没存,回 429
	lbRefuse401                      // 没存,回 401
)

func newMsidLBServer(t *testing.T, failures ...lbFailure) (*msidLBServer, *httptest.Server) {
	t.Helper()
	f := &msidLBServer{failures: failures}
	srv := httptest.NewServer(http.HandlerFunc(f.serve))
	t.Cleanup(srv.Close)
	return f, srv
}

func (f *msidLBServer) serve(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path != "/1/submit-listens" {
		_, _ = w.Write([]byte(`{}`))
		return
	}
	var body struct {
		Payload []struct {
			ListenedAt    int64       `json:"listened_at"`
			TrackMetadata lbTrackMeta `json:"track_metadata"`
		} `json:"payload"`
	}
	b, _ := io.ReadAll(r.Body)
	_ = json.Unmarshal(b, &body)
	if f.onSubmit != nil {
		f.onSubmit()
	}
	if f.onStored != nil {
		defer f.onStored()
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	failure := lbFailure(-1)
	if len(f.failures) > 0 {
		failure, f.failures = f.failures[0], f.failures[1:]
	}
	if failure != lbRefuse429 && failure != lbRefuse401 {
		for _, p := range body.Payload {
			m := p.TrackMetadata
			row := strings.ToLower(fmt.Sprintf("%d|%s|%s|%s|%v|%v", p.ListenedAt, m.ArtistName, m.TrackName, m.ReleaseName,
				m.AdditionalInfo["tracknumber"], m.AdditionalInfo["duration_ms"]))
			if !slices.Contains(f.stored, row) {
				f.stored = append(f.stored, row)
			}
		}
	}
	switch failure {
	case lbStoreThenDrop:
		conn, _, err := w.(http.Hijacker).Hijack()
		if err == nil {
			_ = conn.Close()
		}
	case lbStoreThen502:
		w.WriteHeader(http.StatusBadGateway)
	case lbRefuse429:
		w.WriteHeader(http.StatusTooManyRequests)
	case lbRefuse401:
		w.WriteHeader(http.StatusUnauthorized)
	default:
		_, _ = w.Write([]byte(`{"status":"ok"}`))
	}
}

func (f *msidLBServer) rows() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return slices.Clone(f.stored)
}

// flakyCatalog:编目服务,down 为真时一律回限流(查不成、不缓存),之后照常把「陶喆, 卢广仲 / 那个女孩」判成「陶喆 / 那個女孩」。
func flakyCatalog(t *testing.T) (down *atomic.Bool) {
	t.Helper()
	down = &atomic.Bool{}
	down.Store(true)
	col, cs := newCatalogServer(t, parityResponses())
	front := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if down.Load() {
			_, _ = w.Write([]byte(`{"error":29,"message":"Rate limit exceeded"}`))
			return
		}
		cs.srv.Config.Handler.ServeHTTP(w, r)
	}))
	t.Cleanup(front.Close)
	col.baseURL = front.URL
	withLBCatalog(t, col)
	return down
}

func taoTrack() snapshot {
	return snapshot{Title: "那个女孩", Artist: "陶喆, 卢广仲", Album: "专辑乙", Bundle: "com.apple.Music", Duration: 267}
}

// taoTrackDeluxe:同一首,播放器隔一阵把专辑和时长补全之后的样子。
func taoTrackDeluxe() snapshot {
	s := taoTrack()
	s.Album, s.Duration = "专辑乙 (豪华版)", 267.4
	return s
}

func newLBResendEnv(t *testing.T, failures ...lbFailure) (*lbRulesEnv, *msidLBServer, *atomic.Bool) {
	t.Helper()
	env := newLBRulesEnv(t, false, taoTrack(), taoTrackDeluxe()) // 两种写法都不起后台解析,免得请求漏到后面的用例里
	resetLBLookupForTest(t)
	withLBWriteMode(t, lastfmMatchSmart)
	down := flakyCatalog(t)
	fake, srv := newMsidLBServer(t, failures...)
	env.useLB(srv.URL, srv.Client())
	return env, fake, down
}

// useLB 换一个新的 ListenBrainz 客户端(限速、令牌被拒的冷却都从头算)。
func (e *lbRulesEnv) useLB(root string, hc *http.Client) {
	e.p.lb = &lbClient{root: root, token: "tok", hc: hc}
}

func (e *lbRulesEnv) retryRound() int {
	return processLBRetry(context.Background(), func(ctx context.Context, at int64, m lbTrackMeta) error {
		return lbSubmitDelivered(ctx, e.p.lb, at, m)
	})
}

// submitListen 走一遍漏斗,并在测试协程里处理结果。
func (e *lbRulesEnv) submitListen(t *testing.T, s *playSession) {
	t.Helper()
	s.submitting = true
	e.p.submitSingleAsync(s, s.meta, s.startedAt.Unix())
	e.applyNextSubmit(t)
}

func queuedLBItems(t *testing.T) []lbRetryItem {
	t.Helper()
	lbRetryMu.Lock()
	defer lbRetryMu.Unlock()
	return loadLBRetryLocked()
}

func wantOneLBRow(t *testing.T, f *msidLBServer, names string) {
	t.Helper()
	if rows := f.rows(); len(rows) != 1 || !strings.Contains(rows[0], "|"+names+"|") {
		t.Fatalf("ListenBrainz 上该只有 1 条「%s」,got %d:\n%s", names, len(rows), strings.Join(rows, "\n"))
	}
}

const (
	taoAsPlayed  = "陶喆, 卢广仲|那个女孩"
	taoAsMatched = "陶喆|那個女孩"
)

// 第一次编目没查成、按原样发出,ListenBrainz 收下了但回执没到;重发时编目查成了。只该有一条。
func TestLBResendAfterLostReceiptKeepsOneListen(t *testing.T) {
	for name, failure := range map[string]lbFailure{"连接断开": lbStoreThenDrop, "网关 502": lbStoreThen502} {
		t.Run(name+",会话结束后由待重发队列重发", func(t *testing.T) {
			env, fake, down := newLBResendEnv(t, failure, failure)
			s := lbRulesSession(taoTrack(), 200)
			s.ended = true
			env.submitListen(t, s)
			down.Store(false)
			if n := env.retryRound(); n != 1 || len(queuedLBItems(t)) != 0 {
				t.Fatalf("待重发队列该送达 1 条、清空,got %d,剩 %+v", n, queuedLBItems(t))
			}
			wantOneLBRow(t, fake, taoAsPlayed)
		})
		t.Run(name+",歌还在放、十几秒后重试", func(t *testing.T) {
			env, fake, down := newLBResendEnv(t, failure, failure)
			s := lbRulesSession(taoTrack(), 200)
			env.submitListen(t, s)
			if s.listenSent || s.listenRetryAt.IsZero() {
				t.Fatal("没收到回执,该排下一次重试")
			}
			down.Store(false)
			s.meta = taoTrackDeluxe()
			prefetchLBCatalog(context.Background(), lbMeta(taoTrack())) // 「正在播放」那一路先查成了编目
			env.submitListen(t, s)
			if !s.listenSent {
				t.Fatal("重试该送达")
			}
			wantOneLBRow(t, fake, taoAsPlayed)
		})
	}
	// 反过来:第一次按匹配条目发出,重发之前用户把匹配模式换成了「原始」。
	t.Run("中途换了匹配模式,照旧写法重发", func(t *testing.T) {
		env, fake, down := newLBResendEnv(t, lbStoreThenDrop, lbStoreThenDrop)
		down.Store(false)
		s := lbRulesSession(taoTrack(), 200)
		s.ended = true
		env.submitListen(t, s)
		withLBWriteMode(t, lastfmMatchRaw)
		if n := env.retryRound(); n != 1 {
			t.Fatalf("该送达 1 条,got %d", n)
		}
		wantOneLBRow(t, fake, taoAsMatched)
	})
}

// 确定没送达的(没连上、限速、令牌被拒)不记,重发时按当时的结论重新改写。
func TestLBResendRewritesWhenNeverDelivered(t *testing.T) {
	for name, failures := range map[string][]lbFailure{
		"没连上": nil, "限速": {lbRefuse429, lbRefuse429}, "令牌被拒": {lbRefuse401},
	} {
		t.Run(name, func(t *testing.T) {
			env, fake, down := newLBResendEnv(t, failures...)
			root, hc := env.p.lb.root, env.p.lb.hc
			if failures == nil {
				closed := httptest.NewServer(http.NotFoundHandler())
				closed.Close()
				env.useLB(closed.URL, hc)
			}
			s := lbRulesSession(taoTrack(), 200)
			s.ended = true
			env.submitListen(t, s)
			if q := queuedLBItems(t); len(q) != 1 || q[0].Sent != nil {
				t.Fatalf("该进队列、不带发过的写法:%+v", q)
			}
			if raw, _ := os.ReadFile(lbRetryPath); strings.Contains(string(raw), `"sent"`) {
				t.Fatalf("没有发过的写法时不写这个键:%s", raw)
			}
			down.Store(false)
			env.useLB(root, hc)
			if n := env.retryRound(); n != 1 {
				t.Fatalf("该送达 1 条,got %d", n)
			}
			wantOneLBRow(t, fake, taoAsMatched)
		})
	}
	// 同一次 submit 里先丢了回执、再被限速:前一次可能已经收下,不能当成没送达。
	t.Run("先丢回执再被限速", func(t *testing.T) {
		env, fake, down := newLBResendEnv(t, lbStoreThenDrop, lbRefuse429)
		root, hc := env.p.lb.root, env.p.lb.hc
		s := lbRulesSession(taoTrack(), 200)
		s.ended = true
		env.submitListen(t, s)
		down.Store(false)
		env.useLB(root, hc)
		env.retryRound()
		wantOneLBRow(t, fake, taoAsPlayed)
	})
}

// 旧版本写的队列文件(没有 sent)照常读;它重发时丢了回执,发过的写法在请求发出去之前就写回了文件,进程重启后照那份再发。
func TestLBRetryQueueRemembersWhatItSentAcrossRestart(t *testing.T) {
	env, fake, down := newLBResendEnv(t, lbStoreThenDrop, lbStoreThenDrop)
	old := `[{"listened_at":1798000000,"meta":{"artist_name":"陶喆, 卢广仲","track_name":"那个女孩","release_name":"专辑乙",` +
		`"additional_info":{"duration_ms":267000}},"queued_at":1798000300}]`
	if err := os.WriteFile(lbRetryPath, []byte(old), 0o644); err != nil {
		t.Fatal(err)
	}
	var onWire []lbRetryItem
	fake.onSubmit = func() { onWire = queuedLBItems(t) }
	if n := env.retryRound(); n != 0 {
		t.Fatalf("回执没到不算送达,got %d", n)
	}
	if len(onWire) != 1 || onWire[0].Sent == nil || onWire[0].Sent.TrackName != "那个女孩" {
		t.Fatalf("请求到服务器时队列文件里该已经记着发的那份:%+v", onWire)
	}
	fake.onSubmit = nil
	if q := queuedLBItems(t); len(q) != 1 || q[0].Sent == nil || q[0].Meta.TrackName != "那个女孩" || q[0].QueuedAt != 1798000300 {
		t.Fatalf("队列里该留着、带发过的写法:%+v", q)
	}
	down.Store(false)
	if n := env.retryRound(); n != 1 || len(queuedLBItems(t)) != 0 {
		t.Fatalf("该送达、移出,got %d,剩 %+v", n, queuedLBItems(t))
	}
	wantOneLBRow(t, fake, taoAsPlayed)
}

// 进程退出时请求还在路上、结果回不来:别的会话那条进待重发队列、当前会话那条走同步兜底,都照已经发出去的那份再发。
func TestLBExitWhileSubmitInFlightResendsSamePayload(t *testing.T) {
	for _, current := range []bool{false, true} {
		t.Run(map[bool]string{false: "上一首", true: "当前这一首"}[current], func(t *testing.T) {
			env, fake, down := newLBResendEnv(t)
			ctx, cancel := context.WithCancel(context.Background())
			env.p.ctx = ctx
			arrived, release := make(chan struct{}), make(chan struct{})
			var once sync.Once
			fake.onStored = func() {
				once.Do(func() {
					close(arrived)
					<-release
				})
			}
			s := lbRulesSession(taoTrack(), 200)
			s.submitting = true
			s.ended = !current
			if current {
				env.p.sess = s
			}
			env.p.submitSingleAsync(s, s.meta, s.startedAt.Unix())
			<-arrived
			cancel()
			close(release)
			down.Store(false)
			env.p.drainSubmitsOnExit()
			env.p.flushSessionOnExit(context.Background())
			if !current {
				if q := queuedLBItems(t); len(q) != 1 || q[0].Sent == nil {
					t.Fatalf("该进队列、带发过的写法:%+v", q)
				}
				if n := env.retryRound(); n != 1 {
					t.Fatalf("该送达 1 条,got %d", n)
				}
			}
			wantOneLBRow(t, fake, taoAsPlayed)
		})
	}
}

// 队列装不下、挪进留档再挪回来的,发过的写法跟着走。
func TestLBQueueOverflowKeepsSentPayload(t *testing.T) {
	env, fake, down := newLBResendEnv(t, lbStoreThenDrop, lbStoreThenDrop)
	s := lbRulesSession(taoTrack(), 200)
	s.ended = true
	env.submitListen(t, s)
	items := queuedLBItems(t)
	for i := range lbRetryMaxItems - 1 {
		items = append(items, lbRetryItem{ListenedAt: int64(1_700_000_000 + i), Meta: lbTrackMeta{ArtistName: "A", TrackName: fmt.Sprint(i)}})
	}
	saveLBRetryLocked(items)
	enqueueLBRetry(1_790_000_000, lbTrackMeta{ArtistName: "A", TrackName: "最新"})
	saveLBRetryLocked(nil)
	if n := refillLBRetryFromUnsent(lbRetryRefillBatch); n != 1 {
		t.Fatalf("该挪回 1 条,got %d", n)
	}
	down.Store(false)
	env.retryRound()
	wantOneLBRow(t, fake, taoAsPlayed)
}

// 会话已经退出、请求还没发出去就被取消的那次,不动退出兜底记下的载荷。
func TestLBCanceledSubmitLeavesRecordedPayloadAlone(t *testing.T) {
	env, fake, _ := newLBResendEnv(t)
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	record := &lbSentPayload{}
	noted := 0
	record.persist = func(*lbTrackMeta) { noted++ }
	meta := lbMeta(taoTrack())
	meta.sent = record
	if err := env.p.lb.submit(ctx, "single", 1_790_000_000, meta); !errors.Is(err, context.Canceled) {
		t.Fatalf("err = %v", err)
	}
	if noted != 0 || len(fake.rows()) != 0 {
		t.Errorf("取消了的提交不该记、不该发:记了 %d 次,服务器 %v", noted, fake.rows())
	}
}

// 续接回来还挂着的那条也带着记录:到点交出去、丢了回执,之后的重试照样认得。
func TestLBResumedPendingListenRecordsWhatItSends(t *testing.T) {
	track := taoTrack()
	suppressEnrichResolveForTest(t, enrichKey(track.Artist, track.Title, track.Album))
	r := &sessionResumeFile{Key: "k", AppPID: 1, PlaySeq: 2, StartedAt: 1_800_000_000, PlayedSecs: 30, LBPending: true, SavedAt: time.Now().UnixMilli()}
	p := &poller{resume: r, app: &appPlayback{marks: appPlaybackMarks{pid: 1, playSeq: 2, key: "k"}}}
	s := &playSession{key: "k", meta: track, startedAt: time.Now()}
	if !p.resumeSession(s, time.Now()) || s.lbPending == nil {
		t.Fatal("应续接、挂着 ListenBrainz 那条")
	}
	if s.lbPending.lm.sent == nil || s.lbPending.lm.sent != s.lbSent {
		t.Error("挂着的那条要带上会话的记录(lbListenMeta)")
	}
}

func TestLBSentPayloadMatchesListenedAt(t *testing.T) {
	var none *lbSentPayload
	none.noteSending(1, lbTrackMeta{})()
	if _, ok := none.load(1); ok {
		t.Error("没有记录时没有发过的载荷")
	}
	s := &lbSentPayload{}
	undo := s.noteSending(100, lbTrackMeta{TrackName: "甲", sent: s})
	if m, ok := s.load(100); !ok || m.TrackName != "甲" || m.sent != nil {
		t.Errorf("load(100) = %+v, %v", m, ok)
	}
	if _, ok := s.load(200); ok {
		t.Error("另一次收听(别的时刻)不能用这份")
	}
	undoLater := s.noteSending(100, lbTrackMeta{TrackName: "乙"})
	undo()
	if m, ok := s.load(100); !ok || m.TrackName != "乙" {
		t.Errorf("只撤自己记的那份,got %+v, %v", m, ok)
	}
	undoLater()
	if _, ok := s.load(100); ok {
		t.Error("撤掉之后不该还在")
	}
}

func TestLBNotDelivered(t *testing.T) {
	for _, c := range []struct {
		status int
		wrote  bool
		want   bool
	}{
		{0, false, true}, {0, true, false}, // 没拿到响应:请求头写出去过就说不准,哪怕最后报的是拨号错误
		{200, true, false}, {302, true, false}, {400, true, true}, {429, true, true}, {499, true, true}, {500, true, false}, {504, true, false},
	} {
		if got := lbNotDelivered(c.status, c.wrote); got != c.want {
			t.Errorf("lbNotDelivered(%d, %v) = %v, want %v", c.status, c.wrote, got, c.want)
		}
	}
}

// 经代理发出去、对方收下了但回执断了,退回直连又连不上:交回来的是直连的拨号错误,不能据此当成没送达。
func TestLBProxyDeliveredThenDirectDialErrorStillCounts(t *testing.T) {
	_, srv := newMsidLBServer(t)
	rt := roundTripFunc(func(r *http.Request) (*http.Response, error) {
		req := r.Clone(r.Context())
		req.URL.Host = strings.TrimPrefix(srv.URL, "http://")
		if resp, err := http.DefaultTransport.RoundTrip(req); err == nil {
			_ = resp.Body.Close()
		}
		return nil, &net.OpError{Op: "dial", Net: "tcp", Err: errors.New("connection refused")}
	})
	c := &lbClient{root: "http://lb.invalid", token: "tok", hc: &http.Client{Transport: rt}}
	ctx, wrote := withRequestWritten(context.Background())
	status, _, err := c.submitOnce(ctx, []byte(`{}`), time.Second, "tok", false)
	if err == nil || !provablyNeverSent(err) {
		t.Fatalf("前提:交回来的是拨号错误,got %v", err)
	}
	if lbNotDelivered(status, wrote.Load()) {
		t.Error("请求头写出去过,不能当成没送达")
	}
}
