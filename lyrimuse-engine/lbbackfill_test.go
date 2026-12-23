package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

// fakeLBServer 是测试用的 ListenBrainz:按「listened_at + 曲名」去重存收听(同真服务),记下每次 import 的条数;
// failAfter > 0 时第 failAfter 次之后的 import 一律回 503;reject 里的曲名让含它的整批回 400。
type fakeLBServer struct {
	mu        sync.Mutex
	stored    map[string]bool
	batches   []int
	types     []string
	imports   int
	failAfter int
	reject    map[string]bool
	gets      int
	auth      []string
}

func newFakeLBServer(t *testing.T) (*fakeLBServer, *httptest.Server) {
	t.Helper()
	f := &fakeLBServer{stored: map[string]bool{}, reject: map[string]bool{}}
	srv := httptest.NewServer(http.HandlerFunc(f.serve))
	t.Cleanup(srv.Close)
	return f, srv
}

func (f *fakeLBServer) serve(w http.ResponseWriter, r *http.Request) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if r.Method == http.MethodGet && strings.HasSuffix(r.URL.Path, "/listens") {
		f.gets++
		maxTS, _ := strconv.ParseInt(r.URL.Query().Get("max_ts"), 10, 64)
		var listens []map[string]any
		for k := range f.stored {
			at, _ := strconv.ParseInt(strings.SplitN(k, "|", 2)[0], 10, 64)
			if at < maxTS {
				listens = append(listens, map[string]any{"listened_at": at,
					"track_metadata": map[string]any{"artist_name": "?", "track_name": strings.SplitN(k, "|", 2)[1]}})
			}
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"payload": map[string]any{"count": len(listens), "listens": listens}})
		return
	}
	if r.Method != http.MethodPost || r.URL.Path != "/1/submit-listens" {
		http.NotFound(w, r)
		return
	}
	f.auth = append(f.auth, r.Header.Get("Authorization"))
	f.imports++
	if f.failAfter > 0 && f.imports > f.failAfter {
		http.Error(w, "down", http.StatusServiceUnavailable)
		return
	}
	var body struct {
		ListenType string `json:"listen_type"`
		Payload    []struct {
			ListenedAt    int64       `json:"listened_at"`
			TrackMetadata lbTrackMeta `json:"track_metadata"`
		} `json:"payload"`
	}
	b, _ := io.ReadAll(r.Body)
	if err := json.Unmarshal(b, &body); err != nil || len(body.Payload) > lbImportMaxListens {
		http.Error(w, "bad", http.StatusBadRequest)
		return
	}
	for _, p := range body.Payload {
		if f.reject[p.TrackMetadata.TrackName] {
			http.Error(w, `{"error":"bad listen"}`, http.StatusBadRequest)
			return
		}
	}
	f.types = append(f.types, body.ListenType)
	f.batches = append(f.batches, len(body.Payload))
	for _, p := range body.Payload {
		f.stored[strconv.FormatInt(p.ListenedAt, 10)+"|"+p.TrackMetadata.TrackName] = true
	}
	_, _ = w.Write([]byte(`{"status":"ok"}`))
}

// setUpLBBackfill 把收听日志、待重发队列、留档、features 名单都指到临时目录,请求间隔调成 0。
func setUpLBBackfill(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	savedLog, savedRetry, savedUnsent, savedPause := listenLogPath, lbRetryPath, lbUnsentPath, lbBackfillPause
	savedExclude, savedFeatures, savedProgress := lastfmExcludePath, features(), lbBackfillProgressPath
	t.Cleanup(func() {
		listenLogPath, lbRetryPath, lbUnsentPath, lbBackfillPause = savedLog, savedRetry, savedUnsent, savedPause
		setLastfmExcludePath(savedExclude)
		setFeatures(savedFeatures)
		lbBackfillProgressPath = savedProgress
	})
	listenLogPath = filepath.Join(dir, "listens.jsonl")
	lbRetryPath = filepath.Join(dir, "lb-retry.json")
	lbUnsentPath = filepath.Join(dir, "lb-unsent.jsonl")
	lbBackfillProgressPath = filepath.Join(dir, "progress.json")
	lbBackfillPause = 0
	setLastfmExcludePath(filepath.Join(dir, "features.json"))
	return dir
}

func lbTarget(srv *httptest.Server) lbBackfillTarget {
	return lbBackfillTarget{root: srv.URL, token: "tok", user: "me", hc: &http.Client{Timeout: 5 * time.Second}}
}

func TestLBBackfillSplitsIntoBatchesOfAThousand(t *testing.T) {
	setUpLBBackfill(t)
	base := time.Now().Add(-90 * 24 * time.Hour).Unix()
	for i := 0; i < 2345; i++ {
		appendListen("", "Artist", "Song "+strconv.Itoa(i), "Album", base+int64(i)*300, 200)
	}
	f, srv := newFakeLBServer(t)
	out := runLBBackfill(context.Background(), lbTarget(srv), false)
	if out.Accepted != 2345 || out.Remaining != 0 || out.AbortedReason != "" {
		t.Fatalf("outcome: %+v", out)
	}
	if !reflect.DeepEqual(f.batches, []int{1000, 1000, 345}) {
		t.Fatalf("batches = %v, want 1000, 1000, 345", f.batches)
	}
	for _, typ := range f.types {
		if typ != "import" {
			t.Fatalf("listen_type = %q, want import", typ)
		}
	}
	if f.auth[0] != "Token tok" {
		t.Fatalf("authorization header = %q", f.auth[0])
	}
	// 交过的都记了标记:再跑一次什么都不交。
	if again := runLBBackfill(context.Background(), lbTarget(srv), false); again.Eligible != 0 || f.imports != 3 {
		t.Fatalf("second run should find nothing: %+v, imports=%d", again, f.imports)
	}
	if _, err := os.Stat(lbBackfillProgressPath); !os.IsNotExist(err) {
		t.Fatalf("progress file should be removed after the run, stat err = %v", err)
	}
}

func TestLBBackfillOnlySubmitsListensNotYetOnListenBrainz(t *testing.T) {
	dir := setUpLBBackfill(t)
	base := time.Now().Add(-48 * time.Hour).Unix()
	appendListen("", "A", "pending", "", base, 200)
	appendListenFrom("", "com.apple.Music", "A", "accepted live", "", base+300, 200, true)
	appendListen("", "A", "marked earlier", "", base+600, 200)
	if err := markLBBackfilled([]listenLogLine{{UTS: base + 600}}, "b"); err != nil {
		t.Fatal(err)
	}
	appendListen("", "A", "rejected earlier", "", base+900, 200)
	if err := markLBBackfilled([]listenLogLine{{UTS: base + 900}}, "bx"); err != nil {
		t.Fatal(err)
	}
	appendListen("", "Lyrimuse测试 合成", "test track", "", base+1200, 200)
	appendListen("", "A", "short", "", base+1500, 12)
	appendListenFrom("", spotifyBundleID, "A", "excluded player", "", base+1800, 200, false)
	appendListen("", "A", "in retry queue", "", base+2100, 200)
	appendListen("", "A", "kept unsent", "", base+2400, 200)
	appendListen("", "A", "already on server", "", base+2700, 200)
	enqueueLBRetry(base+2100, lbTrackMeta{ArtistName: "A", TrackName: "in retry queue"})
	keepUnsentLBListen(base+2400, lbTrackMeta{ArtistName: "A", TrackName: "kept unsent"}, "rejected")
	if err := os.WriteFile(filepath.Join(dir, "features.json"), []byte(`{"listenbrainz_excluded_bundles":["`+spotifyBundleID+`"]}`), 0o644); err != nil {
		t.Fatal(err)
	}

	f, srv := newFakeLBServer(t)
	// ListenBrainz 上已有一条同一首、开始时刻差 4 秒(别的客户端导入的)。
	f.stored[strconv.FormatInt(base+2704, 10)+"|already on server"] = true

	dry := runLBBackfill(context.Background(), lbTarget(srv), true)
	if dry.Eligible != 2 || dry.Oldest != base || dry.Newest != base+2700 || f.imports != 0 || f.gets != 0 {
		t.Fatalf("dry run: %+v imports=%d gets=%d", dry, f.imports, f.gets)
	}
	out := runLBBackfill(context.Background(), lbTarget(srv), false)
	if out.Accepted != 1 || out.AlreadyThere != 1 || out.Remaining != 0 {
		t.Fatalf("outcome: %+v", out)
	}
	if !f.stored[strconv.FormatInt(base, 10)+"|pending"] || len(f.stored) != 2 {
		t.Fatalf("server holds %v", f.stored)
	}
	fold := foldListenLog(readListenLog())
	if !fold.lbDone[base] || !fold.lbDone[base+2700] {
		t.Fatalf("both should be marked done: %v", fold.lbDone)
	}
}

func TestLBBackfillResumesAfterPartialFailure(t *testing.T) {
	setUpLBBackfill(t)
	base := time.Now().Add(-200 * 24 * time.Hour).Unix()
	for i := 0; i < 2500; i++ {
		appendListen("", "Artist", "Song "+strconv.Itoa(i), "", base+int64(i)*300, 200)
	}
	f, srv := newFakeLBServer(t)
	f.failAfter = 1
	out := runLBBackfill(context.Background(), lbTarget(srv), false)
	if out.Accepted != 1000 || out.Remaining != 1500 || !strings.HasPrefix(out.AbortedReason, "service unavailable") {
		t.Fatalf("first run: %+v", out)
	}
	if left := runLBBackfill(context.Background(), lbTarget(srv), true); left.Eligible != 1500 || left.Oldest != base+1000*300 {
		t.Fatalf("dry run after failure: %+v", left)
	}
	f.failAfter = 0
	again := runLBBackfill(context.Background(), lbTarget(srv), false)
	if again.Accepted != 1500 || again.Remaining != 0 || again.AbortedReason != "" {
		t.Fatalf("second run: %+v", again)
	}
	if len(f.stored) != 2500 {
		t.Fatalf("server holds %d listens, want 2500", len(f.stored))
	}
}

func TestLBBackfillDedupsResubmittedBatchOnServer(t *testing.T) {
	setUpLBBackfill(t)
	base := time.Now().Add(-10 * 24 * time.Hour).Unix()
	for i := 0; i < 5; i++ {
		appendListen("", "Artist", "Song "+strconv.Itoa(i), "", base+int64(i)*300, 200)
	}
	f, srv := newFakeLBServer(t)
	// 不比对(没给用户名)、收听日志又没记上标记时原样重交:同一份载荷 msid 相同,服务端只存一条(假服务器按 listened_at + 曲名近似)。
	tgt := lbTarget(srv)
	tgt.user = ""
	if out := runLBBackfill(context.Background(), tgt, false); out.Accepted != 5 {
		t.Fatalf("first: %+v", out)
	}
	if err := os.WriteFile(listenLogPath, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 5; i++ {
		appendListen("", "Artist", "Song "+strconv.Itoa(i), "", base+int64(i)*300, 200)
	}
	if out := runLBBackfill(context.Background(), tgt, false); out.Accepted != 5 {
		t.Fatalf("second: %+v", out)
	}
	if len(f.stored) != 5 || f.imports != 2 {
		t.Fatalf("server holds %d after %d imports, want 5 after 2", len(f.stored), f.imports)
	}
}

func TestLBBackfillSplitsRejectedBatchAndMarksTheBadListen(t *testing.T) {
	setUpLBBackfill(t)
	base := time.Now().Add(-3 * 24 * time.Hour).Unix()
	for i := 0; i < 8; i++ {
		appendListen("", "Artist", "Song "+strconv.Itoa(i), "", base+int64(i)*300, 200)
	}
	f, srv := newFakeLBServer(t)
	f.reject["Song 5"] = true
	out := runLBBackfill(context.Background(), lbTarget(srv), false)
	if out.Accepted != 7 || out.Rejected != 1 || out.Remaining != 0 || out.AbortedReason != "" {
		t.Fatalf("outcome: %+v", out)
	}
	if fold := foldListenLog(readListenLog()); !fold.lbRejected[base+5*300] {
		t.Fatal("the rejected listen should be marked bx")
	}
	if again := runLBBackfill(context.Background(), lbTarget(srv), true); again.Eligible != 0 {
		t.Fatalf("rejected listen must not come back: %+v", again)
	}
}

func TestLBBackfillStopsOnTokenRejection(t *testing.T) {
	setUpLBBackfill(t)
	appendListen("", "A", "S", "", time.Now().Add(-time.Hour).Unix(), 200)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet {
			_, _ = w.Write([]byte(`{"payload":{"listens":[]}}`))
			return
		}
		http.Error(w, "nope", http.StatusUnauthorized)
	}))
	defer srv.Close()
	out := runLBBackfill(context.Background(), lbTarget(srv), false)
	if out.AbortedReason != "token rejected" || out.Remaining != 1 || out.Accepted != 0 {
		t.Fatalf("outcome: %+v", out)
	}
	if fold := foldListenLog(readListenLog()); len(fold.lbDone) != 0 || len(fold.lbRejected) != 0 {
		t.Fatal("nothing should be marked when the token is rejected")
	}
}

func TestLBBackfillWithoutTokenSendsNothing(t *testing.T) {
	setUpLBBackfill(t)
	appendListen("", "A", "S", "", time.Now().Add(-time.Hour).Unix(), 200)
	f, srv := newFakeLBServer(t)
	tgt := lbTarget(srv)
	tgt.token = ""
	if out := runLBBackfill(context.Background(), tgt, false); out.AbortedReason != "listenbrainz not connected" || f.imports != 0 {
		t.Fatalf("outcome: %+v imports=%d", out, f.imports)
	}
}

// 「查看…」浮层的清单:待补的每一条(时刻、歌手、歌名、专辑、播放器),顺序同补交,已交的不列。
func TestLBBackfillItemsListPendingListens(t *testing.T) {
	setUpLBBackfill(t)
	base := time.Now().Add(-2 * time.Hour).Unix()
	appendListenFrom("", appleMusicBundleID, "A", "S1", "Al", base, 200, false)
	appendListenFrom("", "", "B", "S2", "", base+300, 180, false)
	appendListenFrom("", appleMusicBundleID, "C", "S3", "", base+600, 180, false)
	if err := markLBBackfilled(pendingLBBackfillListens()[2:], "b"); err != nil {
		t.Fatal(err)
	}
	b, err := json.Marshal(lbBackfillItems(pendingLBBackfillListens()))
	if err != nil {
		t.Fatal(err)
	}
	want := fmt.Sprintf(`[{"uts":%d,"ar":"A","ti":"S1","al":"Al","p":%q},{"uts":%d,"ar":"B","ti":"S2"}]`, base, appleMusicBundleID, base+300)
	if string(b) != want {
		t.Fatalf("items = %s\nwant %s", b, want)
	}
	if out := runLBBackfillCLI(context.Background(), lbBackfillTarget{}, true, true); len(out.Items) != 2 || out.Items[1].Title != "S2" {
		t.Fatalf("-dry-run -list 应列出两条待补: %+v", out.Items)
	}
	if out := runLBBackfillCLI(context.Background(), lbBackfillTarget{}, true, false); out.Items != nil {
		t.Fatalf("不带 -list 不列清单: %+v", out.Items)
	}
}

func TestLBImportItemCarriesPlayerAndDuration(t *testing.T) {
	item := lbImportItem(listenLogLine{UTS: 1700000000, AR: "A", TI: "T", AL: "Al", DUR: 201.4, P: appleMusicBundleID})
	b, err := json.Marshal(item)
	if err != nil {
		t.Fatal(err)
	}
	s := string(b)
	for _, want := range []string{`"listened_at":1700000000`, `"artist_name":"A"`, `"track_name":"T"`, `"release_name":"Al"`,
		`"duration_ms":201400`, `"media_player":"` + mediaPlayerLabel(appleMusicBundleID) + `"`, `"submission_client":"` + clientName + `"`} {
		if !strings.Contains(s, want) {
			t.Fatalf("import item %s is missing %s", s, want)
		}
	}
}

func TestLBListenAlreadyThere(t *testing.T) {
	l := listenLogLine{UTS: 1000, AR: "Artist", TI: "Title"}
	cases := []struct {
		name string
		e    lbExistingListen
		want bool
	}{
		{"same second, other title", lbExistingListen{at: 1000, title: "Other", artist: "Other"}, true},
		{"within slack, same title", lbExistingListen{at: 1000 + lbExistingMatchSlack, title: " title ", artist: "x"}, true},
		{"within slack, same artist", lbExistingListen{at: 1000 - 3, title: "x", artist: "ARTIST"}, true},
		{"within slack, different song", lbExistingListen{at: 1003, title: "x", artist: "y"}, false},
		{"outside slack", lbExistingListen{at: 1000 + lbExistingMatchSlack + 1, title: "Title", artist: "Artist"}, false},
	}
	for _, c := range cases {
		if got := lbListenAlreadyThere([]lbExistingListen{c.e}, l); got != c.want {
			t.Errorf("%s: got %v, want %v", c.name, got, c.want)
		}
	}
}

// 子命令的进度文件名、结果字段跟 App 那边一字不差,不然界面读不到进度、解不出结果。
func TestLBBackfillOutcomeMatchesSwift(t *testing.T) {
	raw, err := os.ReadFile("../lyrimuse/Sources/lyrimuse/Settings/ListenBrainzBackfillService.swift")
	if err != nil {
		t.Fatal(err)
	}
	swift := string(raw)
	want := []string{`"lyrimuse-lb-backfill-progress.json"`, `"backfill-listenbrainz"`, `"-dry-run"`}
	ty := reflect.TypeOf(lbBackfillOutcome{})
	for i := 0; i < ty.NumField(); i++ {
		name := strings.Split(ty.Field(i).Tag.Get("json"), ",")[0]
		want = append(want, "case "+name)
	}
	for _, name := range []string{"total", "done"} {
		want = append(want, "var "+name+": Int")
	}
	want = append(want, `"-list"`)
	// 条目的键在 Swift 里写成 `case x = "键"`,或键跟属性同名时只写 `case 键`。
	it := reflect.TypeOf(lbBackfillItem{})
	for i := 0; i < it.NumField(); i++ {
		key := strings.Split(it.Field(i).Tag.Get("json"), ",")[0]
		if !strings.Contains(swift, `= "`+key+`"`) && !strings.Contains(swift, "case "+key+"\n") {
			t.Fatalf("ListenBrainzBackfillService.swift is missing item key %s", key)
		}
	}
	for _, w := range want {
		if !strings.Contains(swift, w) {
			t.Fatalf("ListenBrainzBackfillService.swift is missing %s", w)
		}
	}
	b, err := os.ReadFile("lbbackfillcli.go")
	if err != nil || !strings.Contains(string(b), `clientName+"-lb-backfill-progress.json"`) {
		t.Fatal("lbbackfillcli.go should write progress to lyrimuse-lb-backfill-progress.json")
	}
}

// 「提交收听的播放器」名单跟 Last.fm 那份各管各的,也按 features.json 的 mtime 热重读。
func TestLBExcludedIsSeparateFromLastfmAndHotReloads(t *testing.T) {
	dir := setUpLBBackfill(t)
	path := filepath.Join(dir, "features.json")
	write := func(body string, mtime time.Time) {
		t.Helper()
		if err := os.WriteFile(path, []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(path, mtime, mtime); err != nil {
			t.Fatal(err)
		}
	}
	base := time.Now().Add(-time.Hour)
	write(`{"lastfm_excluded_bundles":["`+qqMusicBundleID+`"]}`, base)
	if lbExcluded(qqMusicBundleID) || !lastfmExcluded(qqMusicBundleID) {
		t.Fatal("the Last.fm list must not exclude from ListenBrainz")
	}
	write(`{"listenbrainz_excluded_bundles":["`+spotifyBundleID+`","com.apple.Safari"]}`, base.Add(time.Minute))
	if !lbExcluded(spotifyBundleID) || lastfmExcluded(spotifyBundleID) || lastfmExcluded(qqMusicBundleID) {
		t.Fatal("the ListenBrainz list should be read on its own after the file changed")
	}
	if !lbExcluded("com.apple.WebKit.GPU") {
		t.Fatal("Safari's media proxy should map to the host browser")
	}
	write(`{}`, base.Add(2*time.Minute))
	if lbExcluded(spotifyBundleID) {
		t.Fatal("clearing the list should take effect without a restart")
	}
}

// 会话按「提交收听的播放器」排除了 ListenBrainz:不发 LB,本地收听日志照记、不带 B;没排除、LB 收下的那一条日志行带 B=1。
func TestSubmitSingleSkipsListenBrainzForExcludedPlayerAndMarksAccepted(t *testing.T) {
	listenLogMu.Lock()
	savedPath := listenLogPath
	listenLogMu.Unlock()
	t.Cleanup(func() { setListenLogPath(savedPath) })
	setListenLogPath(filepath.Join(t.TempDir(), "listens.jsonl"))

	var posts int
	var mu sync.Mutex
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		posts++
		mu.Unlock()
		_, _ = w.Write([]byte(`{"status":"ok"}`))
	}))
	t.Cleanup(srv.Close)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	p := &poller{ctx: ctx, cfg: &config{}, lb: &lbClient{root: srv.URL, token: "t", hc: srv.Client()},
		submitDoneCh: make(chan submitOutcome, 8)}
	const album = "专辑"
	holdEnrichResolution(t, enrichKey("A", "排除", album), enrichKey("A", "照交", album))

	excluded := &playSession{meta: snapshot{Title: "排除", Artist: "A", Album: album, Duration: 240, Bundle: spotifyBundleID},
		startedAt: time.Now().Add(-5 * time.Minute), submitting: true, lbExcluded: true}
	p.submitSingleAsync(excluded, excluded.meta, excluded.startedAt.Unix())
	if !excluded.listenSent || excluded.submitting || excluded.lbAccepted {
		t.Fatalf("excluded session: listenSent=%v submitting=%v lbAccepted=%v", excluded.listenSent, excluded.submitting, excluded.lbAccepted)
	}
	mu.Lock()
	if posts != 0 {
		t.Fatalf("excluded player must not reach ListenBrainz, got %d posts", posts)
	}
	mu.Unlock()

	kept := &playSession{meta: snapshot{Title: "照交", Artist: "A", Album: album, Duration: 240, Bundle: appleMusicBundleID},
		startedAt: time.Now().Add(-4 * time.Minute), submitting: true}
	p.submitSingleAsync(kept, kept.meta, kept.startedAt.Unix())
	select {
	case r := <-p.submitDoneCh:
		p.applySubmitOutcome(r)
	case <-time.After(5 * time.Second):
		t.Fatal("no outcome for the kept session")
	}
	byTitle := map[string]listenLogLine{}
	for _, l := range readListenLog() {
		byTitle[l.TI] = l
	}
	if l := byTitle["排除"]; l.B != 0 || l.P != spotifyBundleID {
		t.Fatalf("excluded listen line: %+v", l)
	}
	if l := byTitle["照交"]; l.B != 1 || l.P != appleMusicBundleID {
		t.Fatalf("accepted listen line should carry B=1 and the player: %+v", l)
	}
}

// 进度不等整批交完:比对时每读完一页报读到几条(phase=read),记下已有的那一刻、每交成一份就报着落了几条。
// 服务器在收到每个请求时读一次进度文件,看到的就是 App 那一刻轮询得到的。
func TestLBBackfillReportsProgressWhileComparingAndBeforeSubmitting(t *testing.T) {
	setUpLBBackfill(t)
	base := time.Now().Add(-30 * 24 * time.Hour).Unix()
	const n = 10
	for i := 0; i < n; i++ {
		appendListen("", "Artist", "Song "+strconv.Itoa(i), "Album", base+int64(i)*3000, 200)
	}
	already := map[int64]bool{base: true, base + 3000: true, base + 6000: true}

	var mu sync.Mutex
	var seenAtGet []lbBackfillProgress
	var seenAtPost []lbBackfillProgress
	gets := 0
	readProgress := func() lbBackfillProgress {
		var p lbBackfillProgress
		b, err := os.ReadFile(lbBackfillProgressPath)
		if err != nil || json.Unmarshal(b, &p) != nil {
			return lbBackfillProgress{Total: -1}
		}
		return p
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		if r.Method == http.MethodGet {
			seenAtGet = append(seenAtGet, readProgress())
			gets++
			maxTS, _ := strconv.ParseInt(r.URL.Query().Get("max_ts"), 10, 64)
			var listens []map[string]any
			if gets <= 2 {
				// 前两页各 1000 条别人的收听,跟本机哪条都不同一秒,翻页接着往回翻。
				for j := 0; len(listens) < lbImportMaxListens; j++ {
					at := maxTS - 1 - int64(j)
					if (at-base)%3000 == 0 {
						continue
					}
					listens = append(listens, map[string]any{"listened_at": at,
						"track_metadata": map[string]any{"artist_name": "Other", "track_name": "Other"}})
				}
			} else {
				for at := range already {
					listens = append(listens, map[string]any{"listened_at": at,
						"track_metadata": map[string]any{"artist_name": "Artist", "track_name": "x"}})
				}
			}
			_ = json.NewEncoder(w).Encode(map[string]any{"payload": map[string]any{"listens": listens}})
			return
		}
		seenAtPost = append(seenAtPost, readProgress())
		_, _ = w.Write([]byte(`{"status":"ok"}`))
	}))
	t.Cleanup(srv.Close)

	out := runLBBackfill(context.Background(), lbTarget(srv), false)
	if out.Accepted != n-3 || out.AlreadyThere != 3 || out.Remaining != 0 {
		t.Fatalf("outcome: %+v", out)
	}
	wantGets := []lbBackfillProgress{
		{Total: n, Phase: lbBackfillPhaseRead},
		{Total: n, Phase: lbBackfillPhaseRead, Read: 1000},
		{Total: n, Phase: lbBackfillPhaseRead, Read: 2000},
	}
	if !reflect.DeepEqual(seenAtGet, wantGets) {
		t.Fatalf("progress seen while comparing = %+v, want %+v", seenAtGet, wantGets)
	}
	if want := []lbBackfillProgress{{Total: n, Done: 3}}; !reflect.DeepEqual(seenAtPost, want) {
		t.Fatalf("progress seen when submitting = %+v, want %+v (listens already there count before the import)", seenAtPost, want)
	}
}

// 一批对半拆开重交时,前一半交成就报,不等后一半。
func TestLBBackfillReportsProgressBetweenSplitHalves(t *testing.T) {
	setUpLBBackfill(t)
	base := time.Now().Add(-48 * time.Hour).Unix()
	for i := 0; i < 4; i++ {
		appendListen("", "A", "Song "+strconv.Itoa(i), "", base+int64(i)*300, 200)
	}
	f, srv := newFakeLBServer(t)
	f.reject["Song 3"] = true
	var seen []int
	wrapped := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodPost {
			var p lbBackfillProgress
			if b, err := os.ReadFile(lbBackfillProgressPath); err == nil && json.Unmarshal(b, &p) == nil {
				seen = append(seen, p.Done)
			}
		}
		srv.Config.Handler.ServeHTTP(w, r)
	}))
	t.Cleanup(wrapped.Close)
	out := runLBBackfill(context.Background(), lbTarget(wrapped), false)
	if out.Accepted != 3 || out.Rejected != 1 {
		t.Fatalf("outcome: %+v", out)
	}
	// 整批 4 条被拒 → 前 2 条交成 → 后 2 条被拒 → 第 3 条交成 → 第 4 条单条被拒。
	if want := []int{0, 0, 2, 2, 3}; !reflect.DeepEqual(seen, want) {
		t.Fatalf("done seen at each import = %v, want %v", seen, want)
	}
}

// 交之前查匹配条目也报进度(phase=lookup):这一批要查几首、查完几首,done 停在已有着落的条数;每 50 首一组查,服务器在收到每组
// 查询时读进度文件,看到的是前几组查完的首数。查完再交时回到在交那一步。
func TestLBBackfillReportsProgressWhileLookingUpMatches(t *testing.T) {
	setUpLBBackfill(t)
	resetLBLookupForTest(t)
	withLBCatalog(t, nil)
	withLBWriteMode(t, lastfmMatchSmart)
	base := time.Now().Add(-30 * 24 * time.Hour).Unix()
	const n = 120
	for i := 0; i < n; i++ {
		appendListen("", "Artist", "Song "+strconv.Itoa(i), "Album", base+int64(i)*300, 200)
	}
	readProgress := func() lbBackfillProgress {
		var p lbBackfillProgress
		b, err := os.ReadFile(lbBackfillProgressPath)
		if err != nil || json.Unmarshal(b, &p) != nil {
			return lbBackfillProgress{Total: -1}
		}
		return p
	}
	var mu sync.Mutex
	var atLookup, atImport []lbBackfillProgress
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		switch {
		case r.Method == http.MethodGet:
			listens := []map[string]any{}
			for _, at := range []int64{base, base + 300} {
				listens = append(listens, map[string]any{"listened_at": at, "track_metadata": map[string]any{"artist_name": "Artist", "track_name": "x"}})
			}
			_ = json.NewEncoder(w).Encode(map[string]any{"payload": map[string]any{"listens": listens}})
		case r.URL.Path == "/1/metadata/lookup/":
			atLookup = append(atLookup, readProgress())
			var body struct {
				Recordings []map[string]string `json:"recordings"`
			}
			_ = json.NewDecoder(r.Body).Decode(&body)
			out := make([]map[string]any, len(body.Recordings))
			for i := range out {
				out[i] = map[string]any{}
			}
			_ = json.NewEncoder(w).Encode(out)
		default:
			atImport = append(atImport, readProgress())
			_, _ = w.Write([]byte(`{"status":"ok"}`))
		}
	}))
	t.Cleanup(srv.Close)

	out := runLBBackfill(context.Background(), lbTarget(srv), false)
	if out.Accepted != n-2 || out.AlreadyThere != 2 || out.Remaining != 0 {
		t.Fatalf("outcome: %+v", out)
	}
	lookup := func(done int) lbBackfillProgress {
		return lbBackfillProgress{Total: n, Done: 2, Phase: lbBackfillPhaseLookup, LookupDone: done, LookupTotal: n - 2}
	}
	if want := []lbBackfillProgress{lookup(0), lookup(50), lookup(100)}; !reflect.DeepEqual(atLookup, want) {
		t.Fatalf("progress seen at each lookup = %+v, want %+v", atLookup, want)
	}
	if want := []lbBackfillProgress{{Total: n, Done: 2}}; !reflect.DeepEqual(atImport, want) {
		t.Fatalf("progress seen when submitting = %+v, want %+v", atImport, want)
	}
}

// 系统时钟没对准时记下的收听(时刻早于 ListenBrainz 收的下限)不补交。
func TestLBBackfillSkipsTooEarlyListens(t *testing.T) {
	line := listenLogLine{AR: "Adele", TI: "Hello", DUR: 295}
	for uts, want := range map[int64]bool{978_307_260: false, lbMinListenedAt - 1: false, lbMinListenedAt: true, 1_700_000_000: true} {
		line.UTS = uts
		if got := lbBackfillWanted(listenLogFold{}, line); got != want {
			t.Errorf("uts=%d: got %v want %v", uts, got, want)
		}
	}
}
