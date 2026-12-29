package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"reflect"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// bridgeLBHandler:桥接用的假 ListenBrainz。GET listens 回 existing 里那几个时刻的收听,别的请求交给 post(nil = 200)。
func bridgeLBHandler(existing []int64, post http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet && strings.HasSuffix(r.URL.Path, "/listens") {
			rows := []map[string]any{}
			for _, at := range existing {
				rows = append(rows, map[string]any{"listened_at": at, "track_metadata": map[string]any{"artist_name": "x", "track_name": "y"}})
			}
			_ = json.NewEncoder(w).Encode(map[string]any{"payload": map[string]any{"count": len(rows), "listens": rows}})
			return
		}
		if post == nil {
			w.WriteHeader(http.StatusOK)
			return
		}
		post(w, r)
	}
}

// bridgeSyncPoller:配了 LB 的桥接,假 LB 上已有 existing 那几个时刻,数提交次数;forwarded 等集合落在临时目录。
func bridgeSyncPoller(t *testing.T, existing ...int64) (*poller, *atomic.Int32) {
	t.Helper()
	withEnrichCache(t, enrichMap{})
	useMirrorFiles(t)
	var posts atomic.Int32
	srv := httptest.NewServer(bridgeLBHandler(existing, func(w http.ResponseWriter, r *http.Request) {
		posts.Add(1)
		w.WriteHeader(http.StatusOK)
	}))
	t.Cleanup(srv.Close)
	dir := t.TempDir()
	return &poller{
		ctx:                 context.Background(),
		cfg:                 &config{LastfmUser: "someone", LastfmAPIKey: "key", User: "lb-user", Token: "lb-token"},
		lb:                  &lbClient{root: srv.URL, token: "lb-token", user: "lb-user", hc: &http.Client{}},
		fwdSeeded:           true,
		forwarded:           map[int64]bool{},
		lfmMirrored:         map[int64]bool{},
		forwardedSet:        persistedTTLSet{path: dir + "/forwarded.json", ttl: forwardedTTL},
		lfmMirroredSet:      persistedTTLSet{path: dir + "/mirrored.json", ttl: lfmMirroredTTL},
		bridgeForwardDoneCh: make(chan []bridgeForwardResult, 1),
	}, &posts
}

// bridgeRound 跑一轮桥接(拉到 done 这几条),等后台转发回来记账;没起转发就直接返回。
func bridgeRound(t *testing.T, p *poller, now time.Time, done ...lastfmTrack) {
	t.Helper()
	p.applyBridgeResult(bridgeFetchResult{now: now, ok: true, page: lastfmRecentPage{Done: done}})
	if !p.bridgeForwarding {
		return
	}
	select {
	case r := <-p.bridgeForwardDoneCh:
		p.applyBridgeForwardResults(r)
	case <-time.After(3 * time.Second):
		t.Fatal("后台转发没有回结果")
	}
}

// 节流:距上一轮自动或手动真跑不到一小时不跑;起点不早于打开的那一刻,最近 3 天,上一次看完窗口的那一轮更早时从那一轮往前
// 3 天看起,最远 30 天。停手的那一轮只算节流,不推进起点。
func TestListenSyncAutoWindow(t *testing.T) {
	now := syncNow
	h := int64(3600)
	day := 24 * h
	cases := []struct {
		name                                       string
		enabled, lastAuto, lastCovered, lastManual int64
		wantSince                                  int64
		wantDue                                    bool
	}{
		{"off", 0, 0, 0, 0, 0, false},
		{"first round", now.Unix() - 600, 0, 0, 0, now.Unix() - 600, true},
		{"auto 59 minutes ago", now.Unix() - 10*day, now.Unix() - 59*60, now.Unix() - 59*60, 0, 0, false},
		{"blocked 59 minutes ago", now.Unix() - 10*day, now.Unix() - 59*60, now.Unix() - 5*day, 0, 0, false},
		{"manual 30 minutes ago", now.Unix() - 10*day, now.Unix() - 2*h, now.Unix() - 2*h, now.Unix() - 30*60, 0, false},
		{"auto an hour ago", now.Unix() - 10*day, now.Unix() - h, now.Unix() - h, 0, now.Unix() - 3*day - h, true},
		{"blocked for five days", now.Unix() - 20*day, now.Unix() - h, now.Unix() - 5*day, 0, now.Unix() - 8*day, true},
		{"asleep for a week", now.Unix() - 20*day, now.Unix() - 7*day, now.Unix() - 7*day, 0, now.Unix() - 10*day, true},
		{"asleep for two months", now.Unix() - 90*day, now.Unix() - 60*day, now.Unix() - 60*day, 0, now.Unix() - 30*day, true},
		{"turned on yesterday", now.Unix() - day, now.Unix() - 2*h, now.Unix() - 2*h, 0, now.Unix() - day, true},
	}
	for _, c := range cases {
		since, due := listenSyncAutoWindow(c.enabled, c.lastAuto, c.lastCovered, c.lastManual, now, listenSyncAutoInterval)
		if due != c.wantDue || (due && since != c.wantSince) {
			t.Errorf("%s: since=%d due=%v, want since=%d due=%v", c.name, since, due, c.wantSince, c.wantDue)
		}
	}
	if got := listenSyncAutoIntervalOr(0); got != time.Hour {
		t.Errorf("default interval %v", got)
	}
	if got := listenSyncAutoIntervalOr(5); got != listenSyncAutoMinInterval {
		t.Errorf("interval floor %v", got)
	}
}

func (e *syncEnv) auto(dir string, now time.Time, enabledAt int64, sources ...string) listenSyncOutcome {
	sel := map[string]bool{}
	for _, s := range sources {
		sel[s] = true
	}
	return runListenSync(context.Background(), e.t, listenSyncOptions{Dir: dir, Auto: true, EnabledAt: enabledAt, Sources: sel, Now: now,
		Interval: listenSyncAutoInterval})
}

func loadAutoRun(dir string) listenSyncAutoRun {
	listenSyncLedgerMu.Lock()
	defer listenSyncLedgerMu.Unlock()
	return loadListenSyncLedgerLocked().Auto[dir]
}

// 自动同步只搬打开之后的;一小时之内再来一轮什么都不读、不记;过了一小时只交新来的。每一轮记进台账 auto[dir]。
func TestListenSyncAutoOnlyAfterEnabledAndHourly(t *testing.T) {
	e := setUpListenSync(t)
	enabled := syncAt(300)
	e.lfm.tracks = []lastfmTrack{{UTS: syncAt(400), Artist: "王菲", Title: "开之前"}, {UTS: syncAt(200), Artist: "陈奕迅", Title: "开之后"},
		{UTS: syncAt(30), Artist: "周杰伦", Title: "一小时内"}}
	out := e.auto(listenSyncLFMToLB, syncNow, enabled)
	if out.Skipped || out.Accepted != 1 || len(e.lb.imports) != 1 || e.lb.imports[0][0]["listened_at"].(float64) != float64(syncAt(200)) {
		t.Fatalf("first round: %+v imports=%v", out, e.lb.imports)
	}
	if run := loadAutoRun(listenSyncLFMToLB); run.At != syncNow.Unix() || run.Covered != syncNow.Unix() || run.Sent != 1 || run.Accepted != 1 ||
		run.Blocked != "" || run.Error != "" {
		t.Fatalf("auto run record: %+v", run)
	}
	reqs := len(e.lb.auth)
	if again := e.auto(listenSyncLFMToLB, syncNow.Add(59*time.Minute), enabled); !again.Skipped || len(e.lb.auth) != reqs {
		t.Fatalf("within the hour: %+v", again)
	}
	later := syncNow.Add(61 * time.Minute)
	third := e.auto(listenSyncLFMToLB, later, enabled)
	if third.Skipped || third.Accepted != 1 || len(e.lb.imports) != 2 || e.lb.imports[1][0]["listened_at"].(float64) != float64(syncAt(30)) {
		t.Fatalf("after an hour only the new one: %+v imports=%v", third, e.lb.imports)
	}
}

// 停手的几种原因:没连账号、网站开着 Last.fm 导入、读不了 Last.fm(lfm2lb)、查不清网站导入状态,都记进 auto[dir]、一条不交。
func TestListenSyncAutoRecordsWhyItStopped(t *testing.T) {
	cases := []struct {
		name, dir, want string
		setUp           func(e *syncEnv)
	}{
		{"not connected", listenSyncLBToLFM, listenSyncBlockedNotConnected, func(e *syncEnv) { e.t.lfmUser = "" }},
		{"website imports lfm2lb", listenSyncLFMToLB, listenSyncBlockedLBImport, func(e *syncEnv) { e.lb.services = []string{"lastfm"} }},
		{"website imports lb2lfm", listenSyncLBToLFM, listenSyncBlockedLBImport, func(e *syncEnv) { e.lb.services = []string{"lastfm"} }},
		{"needs pro", listenSyncLFMToLB, listenSyncBlockedLastfmReadPro, func(e *syncEnv) { e.lfm.rejectAll = true }},
		{"services unknown", listenSyncLBToLFM, listenSyncBlockedServicesUnknown, func(e *syncEnv) { e.t.lbToken = "wrong" }},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			e := setUpListenSync(t)
			e.lfm.tracks = []lastfmTrack{{UTS: syncAt(200), Artist: "A", Title: "x"}}
			e.lb.add(syncAt(210), "B", "y", "Pano Scrobbler", "")
			c.setUp(e)
			out := e.auto(c.dir, syncNow, syncAt(300), "pano scrobbler")
			if out.Blocked != c.want || len(e.lb.imports) != 0 || e.lfm.posts != 0 {
				t.Fatalf("%+v imports=%d posts=%d", out, len(e.lb.imports), e.lfm.posts)
			}
			if run := loadAutoRun(c.dir); run.Blocked != c.want || run.At != syncNow.Unix() || run.Covered != 0 || run.Sent != 0 {
				t.Fatalf("auto run record: %+v", run)
			}
		})
	}
}

// 读不了 Last.fm 时 ListenBrainz → Last.fm 只交勾过的来源;一组都没勾就不交、写明原因;没有要交的不算停手。
func TestListenSyncAutoWithoutProSendsTickedSourcesOnly(t *testing.T) {
	e := setUpListenSync(t)
	e.lfm.rejectAll = true
	enabled := syncAt(300)
	e.lb.add(syncAt(200), "A", "spotify", "listenbrainz", "")
	e.lb.add(syncAt(190), "B", "pano", "Pano Scrobbler", "")
	if out := e.auto(listenSyncLBToLFM, syncNow, enabled); out.Blocked != listenSyncBlockedNoSources || e.lfm.posts != 0 {
		t.Fatalf("nothing ticked: %+v posts=%d", out, e.lfm.posts)
	}
	if run := loadAutoRun(listenSyncLBToLFM); run.Blocked != listenSyncBlockedNoSources {
		t.Fatalf("auto run record: %+v", run)
	}
	out := e.auto(listenSyncLBToLFM, syncNow.Add(time.Hour), enabled, "spotify")
	if out.Blocked != "" || out.Accepted != 1 || !reflect.DeepEqual(e.lfm.scrobbled, []int64{syncAt(200)}) {
		t.Fatalf("spotify ticked: %+v scrobbled=%v", out, e.lfm.scrobbled)
	}

	f := setUpListenSync(t)
	f.lfm.rejectAll = true
	if out := f.auto(listenSyncLBToLFM, syncNow, enabled); out.Blocked != "" || out.Eligible != 0 {
		t.Fatalf("nothing to send is not a stop: %+v", out)
	}
}

// Last.fm → ListenBrainz 自动同步开着:桥接不再转发完成收听;关掉之后桥接接回来,同步搬过的(台账里的)不再转。
// 反过来,桥接转过的(forwarded)同步也不搬。两条线共用排除集,同一首只到 ListenBrainz 一次。
func TestBridgeAndAutoSyncNeverForwardTheSameListenTwice(t *testing.T) {
	e := setUpListenSync(t)
	now := time.Now()
	old := now.Add(-2 * time.Hour).Unix()
	viaBridge := now.Add(-3 * time.Hour).Unix()
	p, posts := bridgeSyncPoller(t)
	p.forwardedSet.path = forwardedPath

	bridgeRound(t, p, now, lastfmTrack{Artist: "桥接", Title: "转过的", UTS: viaBridge})
	if posts.Load() != 1 || !p.forwarded[viaBridge] {
		t.Fatalf("bridge forwards first: posts=%d forwarded=%v", posts.Load(), p.forwarded)
	}

	withFeatures(t, featureFlags{ListenSyncAutoLFMToLB: true})
	bridgeRound(t, p, now, lastfmTrack{Artist: "同步", Title: "搬过的", UTS: old})
	if posts.Load() != 1 || p.bridgeForwarding || p.forwarded[old] {
		t.Fatalf("auto sync on: bridge must not forward: posts=%d forwarded=%v", posts.Load(), p.forwarded)
	}
	e.lfm.tracks = []lastfmTrack{{UTS: viaBridge, Artist: "桥接", Title: "转过的"}, {UTS: old, Artist: "同步", Title: "搬过的"}}
	out := runListenSync(context.Background(), e.t, listenSyncOptions{Dir: listenSyncLFMToLB, Auto: true, EnabledAt: now.Add(-4 * time.Hour).Unix(),
		Now: now, Interval: listenSyncAutoInterval})
	if out.Accepted != 1 || out.Excluded != 1 || len(e.lb.imports) != 1 || e.lb.imports[0][0]["listened_at"].(float64) != float64(old) {
		t.Fatalf("sync takes only the one the bridge did not: %+v imports=%v", out, e.lb.imports)
	}

	withFeatures(t, featureFlags{})
	bridgeRound(t, p, now, lastfmTrack{Artist: "同步", Title: "搬过的", UTS: old}, lastfmTrack{Artist: "桥接", Title: "转过的", UTS: viaBridge})
	if posts.Load() != 1 || !p.forwarded[old] {
		t.Fatalf("bridge back on must skip what the sync moved: posts=%d forwarded=%v", posts.Load(), p.forwarded)
	}
}

// 跨机器回声:另一台 Mac 已经把同一秒交给了 ListenBrainz(名字、专辑跟这边不一样),桥接不交、记成处理过;不同秒的照交。
func TestBridgeSkipsListenAnotherMacAlreadySent(t *testing.T) {
	now := time.Now()
	echo := now.Add(-20 * time.Minute).Unix()
	real := now.Add(-30 * time.Minute).Unix()
	p, posts := bridgeSyncPoller(t, echo, real+1)
	bridgeRound(t, p, now, lastfmTrack{Artist: "孙燕姿", Title: "一樣的夏天", UTS: echo}, lastfmTrack{Artist: "陈绮贞", Title: "太聪明", UTS: real})
	if posts.Load() != 1 || !p.forwarded[echo] || !p.forwarded[real] {
		t.Fatalf("only the real one goes out: posts=%d forwarded=%v", posts.Load(), p.forwarded)
	}
	if p.lastListen.Title != "太聪明" {
		t.Fatalf("the skipped echo is not a listen from the iPhone: last=%q", p.lastListen.Title)
	}
	if posts.Load() != 1 {
		t.Fatal("unexpected extra submit")
	}
}

// 查不了 ListenBrainz(读接口出错)这一轮一条都不交、不记,下一轮再来。
func TestBridgeForwardsNothingWhenTheCheckFails(t *testing.T) {
	withEnrichCache(t, enrichMap{})
	var posts atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet {
			w.WriteHeader(http.StatusBadGateway)
			return
		}
		posts.Add(1)
	}))
	t.Cleanup(srv.Close)
	p, _ := bridgeSyncPoller(t)
	p.lb.root = srv.URL
	uts := time.Now().Add(-time.Hour).Unix()
	bridgeRound(t, p, time.Now(), lastfmTrack{Artist: "A", Title: "x", UTS: uts})
	if posts.Load() != 0 || p.forwarded[uts] {
		t.Fatalf("check failed: posts=%d forwarded=%v", posts.Load(), p.forwarded)
	}
}

// 观察期:开播不到 10 分钟的这一轮不交也不记,过了观察期再交。
func TestBridgeWaitsOutTheEchoSettle(t *testing.T) {
	now := time.Now()
	uts := now.Add(-5 * time.Minute).Unix()
	p, posts := bridgeSyncPoller(t)
	tr := lastfmTrack{Artist: "Crowd Lu", Title: "PAZ", UTS: uts}
	bridgeRound(t, p, now, tr)
	if posts.Load() != 0 || p.forwarded[uts] {
		t.Fatalf("inside the settle: posts=%d forwarded=%v", posts.Load(), p.forwarded)
	}
	bridgeRound(t, p, now.Add(6*time.Minute), tr)
	if posts.Load() != 1 || !p.forwarded[uts] {
		t.Fatalf("after the settle: posts=%d forwarded=%v", posts.Load(), p.forwarded)
	}
}

// 回放 9 月桥接回声(另一台 Mac 把这台交过的收听当 iPhone 收听又交了一遍):按 bridgeSameSecond + bridgeEchoSettle,数挡住几对、误挡几条
// 真 iPhone 收听。要回放时把 LYRIMUSE_BRIDGE_ECHO_REPLAY 指到那次排查的目录(server/all-listens.json 是删前全量,work-pairs.json 是回声清单)。
func TestBridgeEchoReplay(t *testing.T) {
	dir := os.Getenv("LYRIMUSE_BRIDGE_ECHO_REPLAY")
	if dir == "" {
		t.Skip("LYRIMUSE_BRIDGE_ECHO_REPLAY not set")
	}
	type listen struct {
		InsertedAt int64  `json:"inserted_at"`
		ListenedAt int64  `json:"listened_at"`
		MSID       string `json:"recording_msid"`
		Meta       struct {
			Info map[string]any `json:"additional_info"`
		} `json:"track_metadata"`
	}
	var all []listen
	var pairs []struct {
		At   int64  `json:"listened_at"`
		Echo string `json:"recording_msid"`
		Keep string `json:"保留的那条的msid"`
	}
	for name, v := range map[string]any{"/server/all-listens.json": &all, "/work-pairs.json": &pairs} {
		b, err := os.ReadFile(dir + name)
		if err != nil {
			t.Fatal(err)
		}
		if err := json.Unmarshal(b, v); err != nil {
			t.Fatal(err)
		}
	}
	key := func(at int64, msid string) string { return fmt.Sprint(at, msid) }
	byKey := map[string]listen{}
	byAt := map[int64][]listen{}
	for _, l := range all {
		byKey[key(l.ListenedAt, l.MSID)] = l
		byAt[l.ListenedAt] = append(byAt[l.ListenedAt], l)
	}
	echoes := map[string]bool{}
	for _, p := range pairs {
		echoes[key(p.At, p.Echo)] = true
	}
	settle := int64(bridgeEchoSettle / time.Second)
	// 转发方在 max(回声入库时刻, 开播 + 观察期) 那一刻查 ListenBrainz:那时已入库的收听里同一秒有就不交。
	onLBAt := func(at, when int64, self string) bool {
		var existing []lbExistingListen
		for _, o := range byAt[at] {
			if key(o.ListenedAt, o.MSID) != self && !echoes[key(o.ListenedAt, o.MSID)] && o.InsertedAt <= when {
				existing = append(existing, lbExistingListen{at: o.ListenedAt})
			}
		}
		return bridgeSameSecond(existing, []bridgeForwardItem{{uts: at}})[at]
	}
	blocked := 0
	for _, p := range pairs {
		e := byKey[key(p.At, p.Echo)]
		if onLBAt(p.At, max(e.InsertedAt, p.At+settle), key(p.At, p.Echo)) {
			blocked++
		}
	}
	real, wrong := 0, 0
	for _, l := range all {
		if l.Meta.Info["source"] != "iphone" || echoes[key(l.ListenedAt, l.MSID)] {
			continue
		}
		real++
		if onLBAt(l.ListenedAt, max(l.InsertedAt, l.ListenedAt+settle), key(l.ListenedAt, l.MSID)) {
			wrong++
		}
	}
	t.Logf("echo pairs blocked %d/%d (%.2f%%); real iPhone listens wrongly blocked %d/%d", blocked, len(pairs),
		100*float64(blocked)/float64(len(pairs)), wrong, real)
	if len(pairs) > 0 && float64(blocked)/float64(len(pairs)) < 0.95 || wrong*100 > real {
		t.Fatalf("replay below the bar")
	}
}

// 停手的那一轮不推进窗口:下一轮还从上一次看完的那一轮往前 3 天看起,停手期间到 Last.fm 的收听照样补。
func TestListenSyncAutoBlockedRoundKeepsWindow(t *testing.T) {
	e := setUpListenSync(t)
	day := 24 * time.Hour
	enabled := syncNow.Add(-20 * day).Unix()
	first := syncNow.Add(-6 * day)
	if out := e.auto(listenSyncLFMToLB, first, enabled); out.Blocked != "" || out.AbortedReason != "" {
		t.Fatalf("first round: %+v", out)
	}
	// 停手五天:每小时一轮都只记停手原因。
	e.lfm.rejectAll = true
	for at := first.Add(time.Hour); at.Before(syncNow.Add(-day)); at = at.Add(24 * time.Hour) {
		if out := e.auto(listenSyncLFMToLB, at, enabled); out.Blocked != listenSyncBlockedLastfmReadPro {
			t.Fatalf("blocked round: %+v", out)
		}
	}
	if run := loadAutoRun(listenSyncLFMToLB); run.Covered != first.Unix() {
		t.Fatalf("blocked rounds moved the window: %+v", run)
	}
	// 停手早期 iPhone 记到 Last.fm 的那一首,恢复后的第一轮补上。
	early := first.Add(2 * time.Hour).Unix()
	e.lfm.rejectAll = false
	reloadLastfmKeyVerdicts()
	e.lfm.tracks = []lastfmTrack{{UTS: early, Artist: "王菲", Title: "停手期间"}}
	out := e.auto(listenSyncLFMToLB, syncNow, enabled)
	if out.Accepted != 1 || len(e.lb.imports) != 1 || e.lb.imports[0][0]["listened_at"].(float64) != float64(early) {
		t.Fatalf("recovered round should pick up the listen from the blocked days: %+v imports=%v", out, e.lb.imports)
	}
	if run := loadAutoRun(listenSyncLFMToLB); run.Covered != syncNow.Unix() {
		t.Fatalf("a finished round moves the window: %+v", run)
	}
}

// ListenBrainz → Last.fm:窗口起点后一首歌之内按播完时刻记的 Spotify 收听,Last.fm 上那条开始时刻在起点之前,照样认领、不重复交。
func TestListenSyncAutoEndShiftAtWindowStart(t *testing.T) {
	e := setUpListenSync(t)
	enabled := syncAt(300)
	end := enabled + 60
	e.lb.listens = append(e.lb.listens, map[string]any{"listened_at": end, "track_metadata": map[string]any{
		"artist_name": "Daft Punk", "track_name": "Get Lucky",
		"additional_info": map[string]any{"submission_client": "listenbrainz", "music_service": "spotify.com", "duration_ms": 240000}}})
	e.lfm.tracks = []lastfmTrack{{UTS: end - 240, Artist: "Daft Punk", Title: "Get Lucky"}}
	out := e.auto(listenSyncLBToLFM, syncNow, enabled)
	if out.Blocked != "" || out.Eligible != 0 || out.Matched != 1 || e.lfm.posts != 0 {
		t.Fatalf("the Last.fm start before the window should claim it: %+v posts=%d", out, e.lfm.posts)
	}
}
