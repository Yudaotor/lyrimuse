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
	"sort"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

var syncNow = time.Unix(1_790_000_000, 0)

func syncAt(minutesAgo int) int64 {
	return syncNow.Add(-time.Duration(minutesAgo) * time.Minute).Unix()
}

func planLB2LFM(from, to []syncListen, ex listenSyncExclusions) listenSyncPlan {
	return planListenSync(listenSyncPlanInput{Dir: listenSyncLBToLFM, From: from, To: to, ToReadable: true, Excl: ex, Now: syncNow,
		MaxAge: backfillMaxAge})
}

func planLFM2LB(from, to []syncListen, ex listenSyncExclusions) listenSyncPlan {
	return planListenSync(listenSyncPlanInput{Dir: listenSyncLFMToLB, From: from, To: to, ToReadable: true, Excl: ex, Now: syncNow})
}

func sentTimes(p listenSyncPlan) []int64 {
	out := []int64{}
	for _, l := range p.Send {
		out = append(out, l.UTS)
	}
	return out
}

func lbOther(uts int64, artist, title string) syncListen {
	return syncListen{UTS: uts, Artist: artist, Title: title, Client: "Pano Scrobbler"}
}

// 同一秒不看名字:Last.fm 自动纠正、繁简、合唱署名改的都是名字,不改时间。
func TestListenSyncSameSecondMatchesRegardlessOfNames(t *testing.T) {
	t0 := syncAt(120)
	p := planLB2LFM([]syncListen{lbOther(t0, "孙燕姿", "银泰")}, []syncListen{{UTS: t0, Artist: "Stefanie Sun", Title: "Silver Tide"}}, listenSyncExclusions{})
	if len(p.Send) != 0 || p.MatchedExact != 1 {
		t.Fatalf("same second should count as there: send=%v exact=%d", sentTimes(p), p.MatchedExact)
	}
}

// ±10 秒内歌手族或曲名族相同才算已有;不同族的(专辑连播时相邻的两首)照搬。
func TestListenSyncNearMatchNeedsSameFamily(t *testing.T) {
	t0 := syncAt(120)
	cases := []struct {
		name  string
		other syncListen
		want  int // 要搬的条数
	}{
		{"title family, traditional vs simplified", syncListen{UTS: t0 + 7, Artist: "Somebody Else", Title: "銀泰"}, 0},
		{"title family, catalog noise subtitle", syncListen{UTS: t0 - 9, Artist: "x", Title: "银泰 (2023 Remaster)"}, 0},
		{"artist family, traditional vs simplified", syncListen{UTS: t0 + 10, Artist: "孫燕姿", Title: "完全不同"}, 0},
		{"different family within 10s", syncListen{UTS: t0 + 3, Artist: "周杰伦", Title: "晴天"}, 1},
		{"same family but 11s away", syncListen{UTS: t0 + 11, Artist: "孙燕姿", Title: "银泰"}, 1},
	}
	for _, c := range cases {
		p := planLB2LFM([]syncListen{lbOther(t0, "孙燕姿", "银泰")}, []syncListen{c.other}, listenSyncExclusions{})
		if len(p.Send) != c.want {
			t.Errorf("%s: send=%d want %d", c.name, len(p.Send), c.want)
		}
	}
}

// 按播完时刻记的(ListenBrainz 网站的 Spotify 导入)比 Last.fm 晚一首歌的时长:两个方向都认。
func TestListenSyncSpotifyEndTimeMatchesByDuration(t *testing.T) {
	start := syncAt(300)
	spotify := syncListen{UTS: start + 213, Artist: "Daft Punk", Title: "Get Lucky", Client: "listenbrainz", Service: "spotify.com", DurationMs: 208_000}
	lfm := syncListen{UTS: start, Artist: "Daft Punk", Title: "Get Lucky (feat. Pharrell Williams)"}
	if p := planLB2LFM([]syncListen{spotify}, []syncListen{lfm}, listenSyncExclusions{}); len(p.Send) != 0 || p.MatchedEnd != 1 {
		t.Fatalf("lb2lfm: spotify end time should match the start time on Last.fm: send=%v end=%d", sentTimes(p), p.MatchedEnd)
	}
	if p := planLFM2LB([]syncListen{lfm}, []syncListen{spotify}, listenSyncExclusions{}); len(p.Send) != 0 || p.MatchedEnd != 1 {
		t.Fatalf("lfm2lb: Last.fm start should match the spotify end time on ListenBrainz: send=%v end=%d", sentTimes(p), p.MatchedEnd)
	}
	other := spotify
	other.Title, other.Artist = "Instant Crush", "Julian Casablancas"
	if p := planLB2LFM([]syncListen{other}, []syncListen{lfm}, listenSyncExclusions{}); len(p.Send) != 1 {
		t.Fatal("a different song a track-length apart must not match")
	}
	noDur := spotify
	noDur.DurationMs = 0
	if p := planLB2LFM([]syncListen{noDur}, []syncListen{lfm}, listenSyncExclusions{}); len(p.Send) != 1 {
		t.Fatal("without a duration the end-time tier cannot apply")
	}
	plain := spotify
	plain.Client, plain.Service = "Pano Scrobbler", ""
	if p := planLB2LFM([]syncListen{plain}, []syncListen{lfm}, listenSyncExclusions{}); len(p.Send) != 1 {
		t.Fatal("start-time clients are not shifted by the track length")
	}
}

// 对面一条只能认领一条:单曲循环时一条 Last.fm 记录不能把几次 ListenBrainz 收听都吃掉。
func TestListenSyncClaimsOneToOne(t *testing.T) {
	t0 := syncAt(200)
	from := []syncListen{lbOther(t0, "A", "Loop"), lbOther(t0+5, "A", "Loop"), lbOther(t0+9, "A", "Loop")}
	p := planLB2LFM(from, []syncListen{{UTS: t0 + 5, Artist: "A", Title: "Loop"}}, listenSyncExclusions{})
	if p.Matched != 1 || !reflect.DeepEqual(sentTimes(p), []int64{t0, t0 + 9}) {
		t.Fatalf("one Last.fm listen claims one ListenBrainz listen (the exact one first): matched=%d send=%v", p.Matched, sentTimes(p))
	}
	// 近邻档里也一对一:两条候选抢同一条对面,离得近的那条先认,另一条照搬。
	p = planLB2LFM([]syncListen{lbOther(t0, "A", "Loop"), lbOther(t0+8, "A", "Loop")}, []syncListen{{UTS: t0 + 3, Artist: "A", Title: "Loop"}}, listenSyncExclusions{})
	if p.Matched != 1 || len(p.Send) != 1 {
		t.Fatalf("near tier must claim one-to-one: matched=%d send=%v", p.Matched, sentTimes(p))
	}
}

// 1 小时内的、排在待重发队列或隔离里的不碰;Lyrimuse 自己交过两边的、台账里的不搬。
func TestListenSyncSkipsRecentInFlightOwnAndLedger(t *testing.T) {
	recent := syncAt(30)
	queued, own, synced, keep := syncAt(90), syncAt(100), syncAt(110), syncAt(120)
	from := []syncListen{{UTS: recent, Artist: "a", Title: "r"}, {UTS: queued, Artist: "a", Title: "q"}, {UTS: own, Artist: "a", Title: "o"},
		{UTS: synced, Artist: "a", Title: "s"}, {UTS: keep, Artist: "a", Title: "k"}}
	ex := listenSyncExclusions{own: map[int64]bool{own: true}, inFlight: map[int64]bool{queued: true}, ledger: map[int64]bool{synced: true}}
	p := planLFM2LB(from, nil, ex)
	if !reflect.DeepEqual(sentTimes(p), []int64{keep}) || p.Recent != 1 || p.InFlight != 1 || p.Excluded != 2 {
		t.Fatalf("send=%v recent=%d inFlight=%d excluded=%d", sentTimes(p), p.Recent, p.InFlight, p.Excluded)
	}
	// 窗口起点之前的不看。
	p = planListenSync(listenSyncPlanInput{Dir: listenSyncLFMToLB, From: from, ToReadable: true, Now: syncNow, Since: own})
	if !reflect.DeepEqual(sentTimes(p), []int64{own, queued}) {
		t.Fatalf("since: send=%v", sentTimes(p))
	}
}

// ListenBrainz 上 Lyrimuse 自己交的(本机、iPhone 桥接)、从 Last.fm 搬来的、ListenBrainz 的 Last.fm 导入器交的,两个方向都不搬。
func TestListenSyncExcludesListensThatCameFromLastfmOrLyrimuse(t *testing.T) {
	t0 := syncAt(500)
	from := []syncListen{
		{UTS: t0, Artist: "a", Title: "mac", Client: "lyrimuse", Source: "mac"},
		{UTS: t0 + 300, Artist: "a", Title: "iphone", Client: "lyrimuse", Source: "iphone"},
		{UTS: t0 + 600, Artist: "a", Title: "old client", Client: "applemusic-nowplaying"},
		{UTS: t0 + 900, Artist: "a", Title: "importer", Client: "ListenBrainz lastfm importer v2"},
		{UTS: t0 + 1200, Artist: "a", Title: "synced", Client: "lyrimuse", SyncedFrom: "lastfm"},
		{UTS: t0 + 1500, Artist: "a", Title: "keep", Client: "Pano Scrobbler"},
	}
	p := planLB2LFM(from, nil, listenSyncExclusions{})
	if !reflect.DeepEqual(sentTimes(p), []int64{t0 + 1500}) || p.Excluded != 5 {
		t.Fatalf("send=%v excluded=%d", sentTimes(p), p.Excluded)
	}
}

// Last.fm 读不了时 lb2lfm 不比对,按来源分组;只交勾选了的来源。超过 13 天的只数进 TooOld。
func TestListenSyncGroupsBySourceWhenLastfmUnreadable(t *testing.T) {
	from := []syncListen{
		{UTS: syncAt(200), Artist: "a", Title: "1", Client: "listenbrainz", Service: "spotify.com", DurationMs: 1000},
		{UTS: syncAt(300), Artist: "a", Title: "2", Client: "listenbrainz", Service: "spotify.com", DurationMs: 1000},
		{UTS: syncAt(400), Artist: "a", Title: "3", Client: "Pano Scrobbler"},
		{UTS: syncAt(20 * 24 * 60), Artist: "a", Title: "old", Client: "Pano Scrobbler"},
	}
	to := []syncListen{{UTS: syncAt(200), Artist: "a", Title: "1"}}
	p := planListenSync(listenSyncPlanInput{Dir: listenSyncLBToLFM, From: from, To: to, ToReadable: false, Now: syncNow, MaxAge: backfillMaxAge})
	if !p.SourceGrouped || len(p.Send) != 3 || p.TooOld != 1 || p.Matched != 0 {
		t.Fatalf("grouped=%v send=%d tooOld=%d matched=%d", p.SourceGrouped, len(p.Send), p.TooOld, p.Matched)
	}
	want := []listenSyncSource{{Key: "spotify", Name: "Spotify", Count: 2}, {Key: "pano scrobbler", Name: "Pano Scrobbler", Count: 1}}
	if !reflect.DeepEqual(p.Sources, want) {
		t.Fatalf("sources=%+v", p.Sources)
	}
	send, marked := listenSyncSelectSources(p.Send, p.Sources, nil)
	if len(send) != 0 || marked[0].Selected || marked[1].Selected {
		t.Fatal("no source is selected by default")
	}
	send, marked = listenSyncSelectSources(p.Send, p.Sources, map[string]bool{"pano scrobbler": true})
	if len(send) != 1 || send[0].Title != "3" || !marked[1].Selected || marked[0].Selected {
		t.Fatalf("selected=%+v marked=%+v", send, marked)
	}
}

// ---- 端到端:假 ListenBrainz + 假 Last.fm ----

type syncFakeLB struct {
	mu       sync.Mutex
	listens  []map[string]any
	services []string
	imports  [][]map[string]any
	auth     []string
	// failImport:第几次 import(从 1 数)回 503;hangImport:第几次 import 不回、等客户端断开;dropImports:收下但不存(重跑时只能靠
	// 台账排除);rejectTitle:含这个曲名的 import 整批回 400;onImport / onListens / onLookup:收到请求时先调一下(锁外)。
	// metadata/lookup 一律回查不到。
	failImport  int
	hangImport  int
	dropImports bool
	rejectTitle string
	onImport    func(n int)
	onListens   func()
	onLookup    func()
	importCalls int
	lookups     int
}

func (f *syncFakeLB) serve(w http.ResponseWriter, r *http.Request) {
	if r.Method == http.MethodPost && r.URL.Path == "/1/submit-listens" && f.onImport != nil {
		f.mu.Lock()
		n := f.importCalls + 1
		f.mu.Unlock()
		f.onImport(n)
		if n == f.hangImport {
			f.mu.Lock()
			f.importCalls++
			f.mu.Unlock()
			// 读完请求体服务端才察觉得到客户端断开。
			_, _ = io.Copy(io.Discard, r.Body)
			select {
			case <-r.Context().Done():
			case <-time.After(5 * time.Second):
			}
			return
		}
	}
	if r.Method == http.MethodGet && strings.HasSuffix(r.URL.Path, "/listens") && f.onListens != nil {
		f.onListens()
	}
	if r.URL.Path == "/1/metadata/lookup/" && f.onLookup != nil {
		f.onLookup()
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	switch {
	case r.Method == http.MethodPost && r.URL.Path == "/1/metadata/lookup/":
		f.lookups++
		var body struct {
			Recordings []map[string]string `json:"recordings"`
		}
		_ = json.NewDecoder(r.Body).Decode(&body)
		out := make([]map[string]any, len(body.Recordings))
		for i := range out {
			out[i] = map[string]any{}
		}
		_ = json.NewEncoder(w).Encode(out)
	case r.Method == http.MethodGet && strings.HasSuffix(r.URL.Path, "/services"):
		if r.Header.Get("Authorization") != "Token tok" {
			http.Error(w, "no", http.StatusUnauthorized)
			return
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"user_name": "me", "services": f.services})
	case r.Method == http.MethodGet && strings.HasSuffix(r.URL.Path, "/listens"):
		maxTS, _ := strconv.ParseInt(r.URL.Query().Get("max_ts"), 10, 64)
		var rows []map[string]any
		for _, l := range f.listens {
			if l["listened_at"].(int64) < maxTS {
				rows = append(rows, l)
			}
		}
		sort.Slice(rows, func(i, j int) bool { return rows[i]["listened_at"].(int64) > rows[j]["listened_at"].(int64) })
		if n, _ := strconv.Atoi(r.URL.Query().Get("count")); n > 0 && len(rows) > n {
			rows = rows[:n]
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"payload": map[string]any{"count": len(rows), "listens": rows}})
	case r.Method == http.MethodPost && r.URL.Path == "/1/submit-listens":
		f.auth = append(f.auth, r.Header.Get("Authorization"))
		var body struct {
			ListenType string           `json:"listen_type"`
			Payload    []map[string]any `json:"payload"`
		}
		b, _ := io.ReadAll(r.Body)
		if json.Unmarshal(b, &body) != nil || body.ListenType != "import" {
			http.Error(w, "bad", http.StatusBadRequest)
			return
		}
		f.importCalls++
		if f.importCalls == f.failImport {
			http.Error(w, "unavailable", http.StatusServiceUnavailable)
			return
		}
		for _, p := range body.Payload {
			// 真服务器(listenstore 的 LISTEN_MINIMUM_TS)不收 2002 年 10 月以前的,含一条就整批 400。
			if at, _ := p["listened_at"].(float64); at < 1033430400 {
				http.Error(w, "Value for key listened_at is too low.", http.StatusBadRequest)
				return
			}
			if md, _ := p["track_metadata"].(map[string]any); f.rejectTitle != "" && md["track_name"] == f.rejectTitle {
				http.Error(w, "invalid listen", http.StatusBadRequest)
				return
			}
		}
		f.imports = append(f.imports, body.Payload)
		if f.dropImports {
			_, _ = w.Write([]byte(`{"status":"ok"}`))
			return
		}
		for _, p := range body.Payload {
			at, _ := p["listened_at"].(float64)
			f.listens = append(f.listens, map[string]any{"listened_at": int64(at), "track_metadata": p["track_metadata"]})
		}
		_, _ = w.Write([]byte(`{"status":"ok"}`))
	default:
		http.NotFound(w, r)
	}
}

func (f *syncFakeLB) add(uts int64, artist, title, client, source string) {
	f.listens = append(f.listens, map[string]any{"listened_at": uts, "track_metadata": map[string]any{"artist_name": artist, "track_name": title,
		"additional_info": map[string]any{"submission_client": client, "source": source}}})
}

type syncFakeLFM struct {
	mu        sync.Mutex
	tracks    []lastfmTrack
	rejectAll bool
	ignore    map[int64]string // uts -> ignoredMessage code
	drop      map[int64]bool   // 回执里不出现
	hang      bool             // scrobble 不回(超时)
	scrobbled []int64
	posts     int
	onPost    func() // 收到 scrobble 时先调一下(锁内)
}

func (f *syncFakeLFM) serve(w http.ResponseWriter, r *http.Request) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.rejectAll && r.Method == http.MethodGet {
		w.WriteHeader(http.StatusForbidden)
		_, _ = w.Write([]byte(`{"error":33,"message":"Pro Required - The owner of this API key must have an active Pro subscription"}`))
		return
	}
	if r.Method == http.MethodGet {
		q := r.URL.Query()
		from, _ := strconv.ParseInt(q.Get("from"), 10, 64)
		to, _ := strconv.ParseInt(q.Get("to"), 10, 64)
		page, _ := strconv.Atoi(q.Get("page"))
		var in []lastfmTrack
		for _, tr := range f.tracks {
			if tr.UTS >= from && tr.UTS <= to {
				in = append(in, tr)
			}
		}
		sort.Slice(in, func(i, j int) bool { return in[i].UTS > in[j].UTS })
		const per = 200
		pages := (len(in) + per - 1) / per
		var rows []map[string]any
		for i := (page - 1) * per; i < min(page*per, len(in)); i++ {
			tr := in[i]
			rows = append(rows, map[string]any{"name": tr.Title, "artist": map[string]any{"#text": tr.Artist},
				"album": map[string]any{"#text": tr.Album}, "date": map[string]any{"uts": strconv.FormatInt(tr.UTS, 10)}})
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"recenttracks": map[string]any{
			"@attr": map[string]any{"total": strconv.Itoa(len(in)), "totalPages": strconv.Itoa(pages)}, "track": rows}})
		return
	}
	f.posts++
	if f.onPost != nil {
		f.onPost()
	}
	_ = r.ParseForm()
	if f.hang {
		f.mu.Unlock()
		<-r.Context().Done()
		f.mu.Lock()
		return
	}
	var entries []map[string]any
	accepted := 0
	for i := 0; ; i++ {
		ts := r.PostForm.Get("timestamp[" + strconv.Itoa(i) + "]")
		if ts == "" {
			break
		}
		uts, _ := strconv.ParseInt(ts, 10, 64)
		if f.drop[uts] {
			continue
		}
		code := f.ignore[uts]
		if code == "" {
			code = "0"
			accepted++
			f.scrobbled = append(f.scrobbled, uts)
			f.tracks = append(f.tracks, lastfmTrack{UTS: uts, Artist: r.PostForm.Get("artist[" + strconv.Itoa(i) + "]"),
				Title: r.PostForm.Get("track[" + strconv.Itoa(i) + "]")})
		}
		entries = append(entries, map[string]any{"timestamp": ts, "ignoredMessage": map[string]any{"code": code, "#text": ""}})
	}
	_ = json.NewEncoder(w).Encode(map[string]any{"scrobbles": map[string]any{
		"@attr": map[string]any{"accepted": accepted, "ignored": len(entries) - accepted}, "scrobble": entries}})
}

type syncEnv struct {
	dir string
	lb  *syncFakeLB
	lfm *syncFakeLFM
	t   listenSyncTarget
}

func setUpListenSync(t *testing.T) *syncEnv {
	t.Helper()
	dir := setUpLBBackfill(t)
	saved := []any{lfmRetryPath, forwardedPath, lfmMirroredPath, lastfmScrobbledPath, listenSyncLedgerPath, listenSyncProgressPath,
		lastfmAPIRoot, backfillBatchPause, lastfmKeysPath, lastfmFeedNudgePath, backfillResendDelays}
	t.Cleanup(func() {
		lfmRetryPath, forwardedPath, lfmMirroredPath = saved[0].(string), saved[1].(string), saved[2].(string)
		lastfmScrobbledPath, listenSyncLedgerPath, listenSyncProgressPath = saved[3].(string), saved[4].(string), saved[5].(string)
		lastfmAPIRoot, backfillBatchPause = saved[6].(string), saved[7].(time.Duration)
		lastfmKeysPath, lastfmFeedNudgePath = saved[8].(string), saved[9].(string)
		backfillResendDelays = saved[10].([]time.Duration)
		reloadLastfmKeyVerdicts()
	})
	lfmRetryPath = filepath.Join(dir, "lastfm-retry.json")
	forwardedPath = filepath.Join(dir, "forwarded.json")
	lfmMirroredPath = filepath.Join(dir, "mirrored.json")
	lastfmScrobbledPath = filepath.Join(dir, "scrobbled.json")
	listenSyncLedgerPath = filepath.Join(dir, "listen-sync.json")
	listenSyncProgressPath = filepath.Join(dir, "listen-sync-progress.json")
	lastfmKeysPath, lastfmFeedNudgePath = "", ""
	backfillBatchPause = 0
	backfillResendDelays = nil
	reloadLastfmKeyVerdicts()
	env := &syncEnv{dir: dir, lb: &syncFakeLB{services: []string{"musicbrainz-prod"}}, lfm: &syncFakeLFM{ignore: map[int64]string{}, drop: map[int64]bool{}}}
	lbSrv := httptest.NewServer(http.HandlerFunc(env.lb.serve))
	lfmSrv := httptest.NewServer(http.HandlerFunc(env.lfm.serve))
	t.Cleanup(lbSrv.Close)
	t.Cleanup(lfmSrv.Close)
	lastfmAPIRoot = lfmSrv.URL + "/2.0/"
	hc := &http.Client{Timeout: 5 * time.Second}
	env.t = listenSyncTarget{lbRoot: lbSrv.URL, lbToken: "tok", lbUser: "me", lbHC: hc, lfmUser: "me",
		lfmReadPrimary: "k-" + t.Name(), lfmFixedKey: true, lfmHC: hc}
	env.t.lfm = newLastfmScrobbler("k-"+t.Name(), "s", "sk")
	env.t.lfm.hc, env.t.lfm.user = hc, "me"
	return env
}

func (e *syncEnv) run(dir string, dry bool, sources ...string) listenSyncOutcome {
	sel := map[string]bool{}
	for _, s := range sources {
		sel[s] = true
	}
	return runListenSync(context.Background(), e.t, listenSyncOptions{Dir: dir, DryRun: dry, Sources: sel, Now: syncNow})
}

// Last.fm → ListenBrainz:只交 ListenBrainz 上没有的,带 lyrimuse_sync_from;再跑一次什么都不交;反方向不把它搬回去。
func TestListenSyncLastfmToListenBrainzEndToEnd(t *testing.T) {
	e := setUpListenSync(t)
	t1, t2, t3, t4 := syncAt(300), syncAt(400), syncAt(500), syncAt(600)
	e.lfm.tracks = []lastfmTrack{{UTS: t1, Artist: "王菲", Title: "红豆"}, {UTS: t2, Artist: "陈奕迅", Title: "十年"},
		{UTS: t3, Artist: "周杰伦", Title: "晴天"}, {UTS: t4, Artist: "Mac", Title: "Mine"}}
	e.lb.add(t2, "陳奕迅", "十年", "lyrimuse", "mac")
	e.lb.add(t3+4, "周杰倫", "晴天", "Pano Scrobbler", "")
	// t4 是本机镜像过的那一条:Lyrimuse 自己交过两边,不搬。
	if err := os.WriteFile(lfmMirroredPath, []byte(fmt.Sprintf("[%d]", t4)), 0o644); err != nil {
		t.Fatal(err)
	}
	dry := e.run(listenSyncLFMToLB, true)
	if dry.Blocked != "" || dry.Eligible != 1 || dry.Matched != 2 || dry.Excluded != 1 || dry.Oldest != t1 || len(e.lb.imports) != 0 {
		t.Fatalf("dry run: %+v imports=%d", dry, len(e.lb.imports))
	}
	out := e.run(listenSyncLFMToLB, false)
	if out.Accepted != 1 || out.Remaining != 0 || len(e.lb.imports) != 1 || len(e.lb.imports[0]) != 1 {
		t.Fatalf("run: %+v imports=%v", out, e.lb.imports)
	}
	md := e.lb.imports[0][0]["track_metadata"].(map[string]any)
	info := md["additional_info"].(map[string]any)
	if md["artist_name"] != "王菲" || info["lyrimuse_sync_from"] != "lastfm" || info["submission_client"] != clientName || e.lb.auth[0] != "Token tok" {
		t.Fatalf("payload: %v auth=%v", md, e.lb.auth)
	}
	if again := e.run(listenSyncLFMToLB, false); again.Eligible != 0 || len(e.lb.imports) != 1 {
		t.Fatalf("second run should send nothing: %+v", again)
	}
	back := e.run(listenSyncLBToLFM, false, "pano scrobbler")
	if e.lfm.posts != 0 || back.Eligible != 0 {
		t.Fatalf("the synced listen must not flow back to Last.fm: %+v posts=%d", back, e.lfm.posts)
	}
	if _, err := os.Stat(listenSyncProgressPath); !os.IsNotExist(err) {
		t.Fatal("progress file should be removed after the run")
	}
}

// ListenBrainz → Last.fm(读得了 Last.fm):比对后只交 Last.fm 上没有的;当日上限那条不进台账、停手;没有回执的进台账不再发。
func TestListenSyncListenBrainzToLastfmEndToEnd(t *testing.T) {
	e := setUpListenSync(t)
	a, b, c, d := syncAt(300), syncAt(400), syncAt(500), syncAt(600)
	e.lb.add(a, "A", "on both", "Pano Scrobbler", "")
	e.lb.add(b, "B", "lb only", "Pano Scrobbler", "")
	e.lb.add(c, "C", "no receipt", "Pano Scrobbler", "")
	e.lb.add(d, "D", "mac", "lyrimuse", "mac")
	e.lfm.tracks = []lastfmTrack{{UTS: a, Artist: "A", Title: "on both"}}
	e.lfm.drop[c] = true
	out := e.run(listenSyncLBToLFM, false)
	if !out.LastfmReadable || out.SourceGrouped || out.Accepted != 1 || out.Unknown != 1 || out.Matched != 1 || out.Excluded != 1 {
		t.Fatalf("run: %+v", out)
	}
	if !reflect.DeepEqual(e.lfm.scrobbled, []int64{b}) {
		t.Fatalf("scrobbled=%v", e.lfm.scrobbled)
	}
	if again := e.run(listenSyncLBToLFM, false); again.Eligible != 0 || e.lfm.posts != 1 {
		t.Fatalf("no-receipt listen must not be sent again: %+v posts=%d", again, e.lfm.posts)
	}
}

func TestListenSyncDailyLimitStopsAndKeepsTheRest(t *testing.T) {
	e := setUpListenSync(t)
	for i := 0; i < 3; i++ {
		e.lb.add(syncAt(300+i*10), "A", "t"+strconv.Itoa(i), "Pano Scrobbler", "")
	}
	e.lfm.ignore[syncAt(310)] = lastfmIgnoredDailyLimit
	out := e.run(listenSyncLBToLFM, false)
	if out.AbortedReason == "" || out.Accepted != 2 || out.Remaining != 1 || out.Rejected != 0 {
		t.Fatalf("run: %+v", out)
	}
	if dry := e.run(listenSyncLBToLFM, true); dry.Eligible != 1 {
		t.Fatalf("the limited listen should stay eligible: %+v", dry)
	}
}

// 发出去没拿到回执(超时):整批进台账、不再发。
func TestListenSyncLastfmTimeoutQuarantinesBatch(t *testing.T) {
	e := setUpListenSync(t)
	e.lb.add(syncAt(300), "A", "x", "Pano Scrobbler", "")
	e.lfm.hang = true
	e.t.lfm.hc = &http.Client{Timeout: 200 * time.Millisecond}
	out := e.run(listenSyncLBToLFM, false)
	if out.Unknown != 1 || out.Accepted != 0 || out.AbortedReason == "" {
		t.Fatalf("run: %+v", out)
	}
	e.lfm.hang = false
	if again := e.run(listenSyncLBToLFM, false); again.Eligible != 0 {
		t.Fatalf("a batch with an unknown result must not be resent: %+v", again)
	}
}

// Last.fm 读被拒:lfm2lb 停、写明原因;lb2lfm 按来源分组、默认一组都不交,勾了才交。
func TestListenSyncLastfmReadRejected(t *testing.T) {
	e := setUpListenSync(t)
	e.lfm.rejectAll = true
	e.lb.add(syncAt(300), "A", "spotify", "listenbrainz", "")
	e.lb.add(syncAt(400), "B", "pano", "Pano Scrobbler", "")
	if out := e.run(listenSyncLFMToLB, false); out.Blocked != listenSyncBlockedLastfmReadPro || out.LastfmReadable || len(e.lb.imports) != 0 {
		t.Fatalf("lfm2lb: %+v", out)
	}
	out := e.run(listenSyncLBToLFM, false)
	if !out.SourceGrouped || out.Eligible != 2 || out.Selected != 0 || e.lfm.posts != 0 || len(out.Sources) != 2 {
		t.Fatalf("lb2lfm without a selection: %+v posts=%d", out, e.lfm.posts)
	}
	out = e.run(listenSyncLBToLFM, false, "spotify")
	if out.Accepted != 1 || !reflect.DeepEqual(e.lfm.scrobbled, []int64{syncAt(300)}) {
		t.Fatalf("lb2lfm with spotify selected: %+v scrobbled=%v", out, e.lfm.scrobbled)
	}
}

// ListenBrainz 网站开着 Last.fm 导入:两个方向都停;查不成时照跑、标出没能确认。
func TestListenSyncStopsWhileListenBrainzImportsFromLastfm(t *testing.T) {
	e := setUpListenSync(t)
	e.lb.services = []string{"lastfm"}
	e.lfm.tracks = []lastfmTrack{{UTS: syncAt(300), Artist: "A", Title: "x"}}
	e.lb.add(syncAt(400), "B", "y", "Pano Scrobbler", "")
	for _, dir := range []string{listenSyncLFMToLB, listenSyncLBToLFM} {
		if out := e.run(dir, false, "pano scrobbler"); out.Blocked != listenSyncBlockedLBImport || out.Eligible != 0 {
			t.Fatalf("%s: %+v", dir, out)
		}
	}
	if len(e.lb.imports) != 0 || e.lfm.posts != 0 {
		t.Fatal("nothing should be written while ListenBrainz imports from Last.fm")
	}
	e.t.lbToken = "wrong"
	if out := e.run(listenSyncLFMToLB, true); !out.ServicesUnknown || out.Blocked != "" || out.Eligible != 1 {
		t.Fatalf("unknown services: %+v", out)
	}
}

// 本机收听日志、桥接转过的、本机交 Last.fm 收下的、ListenBrainz 待重发队列里的都不搬到 ListenBrainz。
func TestListenSyncExclusionsReadLocalState(t *testing.T) {
	setUpListenSync(t)
	logged, forwarded, scrobbled, queued := syncAt(100), syncAt(200), syncAt(300), syncAt(400)
	if err := appendListenLogLine(listenLogLine{T: "l", V: listenLogSchemaVersion, UTS: logged, AR: "a", TI: "b"}); err != nil {
		t.Fatal(err)
	}
	_ = os.WriteFile(forwardedPath, []byte(fmt.Sprintf("[%d]", forwarded)), 0o644)
	recordLastfmScrobbled(lastfmScrobbledItem{User: "me", Timestamp: scrobbled, Artist: "a", Title: "b"})
	lbRetryMu.Lock()
	saveLBRetryLocked([]lbRetryItem{{ListenedAt: queued, Meta: lbTrackMeta{ArtistName: "a", TrackName: "b"}}})
	lbRetryMu.Unlock()
	ex := listenSyncExclusionsFor(listenSyncLFMToLB, syncNow)
	for _, uts := range []int64{logged, forwarded, scrobbled} {
		if !ex.own[uts] {
			t.Errorf("uts %d should be excluded as Lyrimuse's own", uts)
		}
	}
	if !ex.inFlight[queued] {
		t.Error("a listen in the ListenBrainz retry queue is still in flight")
	}
	_ = os.WriteFile(lfmRetryPath, []byte(fmt.Sprintf(`[{"timestamp":%d,"artist":"a","track":"b"}]`, queued)), 0o644)
	if ex := listenSyncExclusionsFor(listenSyncLBToLFM, syncNow); !ex.inFlight[queued] || !ex.own[logged] {
		t.Error("lb2lfm: Last.fm retry queue is in flight, local log listens are own")
	}
}

// 台账超过 30 天的剪掉;判重只看保留期内的。
func TestListenSyncLedgerKeepsThirtyDays(t *testing.T) {
	setUpListenSync(t)
	old := syncNow.Add(-listenSyncLedgerKeep - time.Hour)
	if err := recordListenSync(old, []listenSyncLedgerEntry{{Dir: listenSyncLFMToLB, UTS: 1, At: old.Unix()}}); err != nil {
		t.Fatal(err)
	}
	if err := recordListenSync(syncNow, []listenSyncLedgerEntry{{Dir: listenSyncLBToLFM, UTS: 2, At: syncNow.Unix()}}); err != nil {
		t.Fatal(err)
	}
	if got := listenSyncLedgerTimes(syncNow); !reflect.DeepEqual(got, map[int64]bool{2: true}) {
		t.Fatalf("ledger=%v", got)
	}
	// 盘上还留着过期的(别的进程写的、没剪过的)也不算。
	raw := fmt.Sprintf(`{"entries":[{"dir":"lfm2lb","uts":3,"at":%d},{"dir":"lb2lfm","uts":4,"at":%d}]}`, old.Unix(), syncNow.Unix())
	if err := os.WriteFile(listenSyncLedgerPath, []byte(raw), 0o644); err != nil {
		t.Fatal(err)
	}
	if got := listenSyncLedgerTimes(syncNow); !reflect.DeepEqual(got, map[int64]bool{4: true}) {
		t.Fatalf("expired entries on disk must not count: %v", got)
	}
}

func TestParseLBSyncListensReadsSourceFields(t *testing.T) {
	body := `{"payload":{"listens":[{"listened_at":5,"track_metadata":{"artist_name":"a","track_name":"b","release_name":"c",
		"additional_info":{"submission_client":"listenbrainz","music_service":"spotify.com","duration_ms":201000,"lyrimuse_sync_from":"lastfm"}}},
		{"listened_at":6,"track_metadata":{"artist_name":"d","track_name":"e","additional_info":{"duration":"180"}}}]}}`
	got, err := parseLBSyncListens([]byte(body))
	if err != nil {
		t.Fatal(err)
	}
	want := []syncListen{{UTS: 5, Artist: "a", Title: "b", Album: "c", DurationMs: 201000, Client: "listenbrainz", Service: "spotify.com", SyncedFrom: "lastfm"},
		{UTS: 6, Artist: "d", Title: "e", DurationMs: 180000}}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %+v", got)
	}
}

// 结果字段、子命令名与参数、进度文件和台账的文件名、台账里两种运行记录的字段、方向和停手原因跟 App 的 ListenSyncService.swift /
// Core ListenSync.swift 一字不差。
func TestListenSyncOutcomeMatchesSwift(t *testing.T) {
	raw, err := os.ReadFile("../lyrimuse/Sources/lyrimuse/Settings/ListenSyncService.swift")
	if err != nil {
		t.Fatal(err)
	}
	core, err := os.ReadFile("../lyrimuse/Sources/LyrimuseCore/Util/ListenSync.swift")
	if err != nil {
		t.Fatal(err)
	}
	imp, err := os.ReadFile("../lyrimuse/Sources/lyrimuse/Settings/ListenImportService.swift")
	if err != nil {
		t.Fatal(err)
	}
	impCore, err := os.ReadFile("../lyrimuse/Sources/LyrimuseCore/Util/ListenImport.swift")
	if err != nil {
		t.Fatal(err)
	}
	swift := string(raw) + string(core) + string(imp) + string(impCore)
	want := []string{`"-file"`, `"-timeout"`, `"lyrimuse-listen-import-progress.json"`, `"lyrimuse-listen-import-progress-debug.json"`, `"read"`,
		"case " + listenImportErrUnreadable, `"` + listenImportErrTooLarge + `"`, `"` + listenImportErrLovedTracks + `"`,
		"case " + listenImportErrUnrecognized, "case " + listenImportErrEmpty, `"cancelled"`,
		`"lyrimuse-listen-sync-progress.json"`, `"lyrimuse-listen-sync-progress-debug.json"`, `"sync-listens"`, `"-dry-run"`, `"-list"`,
		`"-sources"`, `"-lastfm-root"`, `"-lastfm-user"`, `"-api-root"`, `"-user"`, `"LISTENBRAINZ_TOKEN"`,
		`"` + listenSyncLFMToLB + `"`, `"` + listenSyncLBToLFM + `"`,
		`"` + listenSyncBlockedNotConnected + `"`, `"` + listenSyncBlockedLBImport + `"`, `"` + listenSyncBlockedLastfmReadPro + `"`,
		`"` + listenSyncBlockedServicesUnknown + `"`, `"` + listenSyncBlockedNoSources + `"`, `"-auto"`, `"-since"`, `"-interval"`,
		`"lyrimuse-listen-sync.json"`, `"lyrimuse-listen-sync-debug.json"`, "case auto", "case runs"}
	for _, ty := range []reflect.Type{reflect.TypeOf(listenSyncOutcome{}), reflect.TypeOf(listenSyncSource{}), reflect.TypeOf(listenSyncProgress{}),
		reflect.TypeOf(listenSyncAutoRun{}), reflect.TypeOf(listenSyncRun{}), reflect.TypeOf(listenImportFileStats{})} {
		for i := 0; i < ty.NumField(); i++ {
			name := strings.Split(ty.Field(i).Tag.Get("json"), ",")[0]
			if name != "-" {
				want = append(want, "case "+name)
			}
		}
	}
	it := reflect.TypeOf(syncListen{})
	for i := 0; i < it.NumField(); i++ {
		key := strings.Split(it.Field(i).Tag.Get("json"), ",")[0]
		if key != "-" && !strings.Contains(swift, `= "`+key+`"`) && !strings.Contains(swift, "case "+key+"\n") {
			t.Fatalf("ListenSyncService.swift is missing item key %s", key)
		}
	}
	for _, w := range want {
		if !strings.Contains(swift, w) {
			t.Fatalf("ListenSyncService.swift is missing %s", w)
		}
	}
	b, err := os.ReadFile("listensynccli.go")
	if err != nil || !strings.Contains(string(b), `clientName+"-listen-sync-progress"+suffix+".json"`) {
		t.Fatal("listensynccli.go should write progress to lyrimuse-listen-sync-progress[-debug].json")
	}
	if !strings.Contains(string(b), `clientName+"-listen-import-progress"+suffix+".json"`) {
		t.Fatal("listensynccli.go should write file import progress to lyrimuse-listen-import-progress[-debug].json")
	}
	// 清单那一趟空跑(-file -dry-run -list)不写进度:App 不轮询它,写了会跟同时在跑的预览 / 补交抢同一份文件、收尾时删掉。
	if i, j := strings.Index(string(b), `case *file != "" && *list:`), strings.Index(string(b), `case *file != "":`); i < 0 || j < i {
		t.Fatal("listensynccli.go should skip the progress file for -file -list dry runs")
	}
}

// Last.fm → ListenBrainz:交之前查匹配条目报 phase=lookup(查完几首 / 要查几首),查完回到在交;交的时候每交成或拒收一份就报,
// 拆半时前一半交成就报,不等整批。假服务器在收到每个请求时读进度文件。
func TestListenSyncToListenBrainzReportsLookupAndEachPiece(t *testing.T) {
	e := setUpListenSync(t)
	resetLBLookupForTest(t)
	withLBCatalog(t, nil)
	withLBWriteMode(t, lastfmMatchSmart)
	for i := 0; i < 4; i++ {
		e.lfm.tracks = append(e.lfm.tracks, lastfmTrack{UTS: syncAt(300 + 10*i), Artist: "A", Title: fmt.Sprint("Song ", i)})
	}
	var atLookup, atImport []listenSyncProgress
	peek := func(into *[]listenSyncProgress) {
		var p listenSyncProgress
		if b, err := os.ReadFile(listenSyncProgressPath); err == nil && json.Unmarshal(b, &p) == nil {
			*into = append(*into, p)
		}
	}
	e.lb.onLookup = func() { peek(&atLookup) }
	e.lb.onImport = func(int) { peek(&atImport) }
	e.lb.rejectTitle = "Song 2"
	out := e.run(listenSyncLFMToLB, false)
	if out.Accepted != 3 || out.Rejected != 1 || out.Remaining != 0 {
		t.Fatalf("run: %+v", out)
	}
	want := []listenSyncProgress{{Dir: listenSyncLFMToLB, Total: 4, Phase: lbBackfillPhaseLookup, LookupTotal: 4}}
	if !reflect.DeepEqual(atLookup, want) {
		t.Fatalf("progress seen at lookup = %+v, want %+v", atLookup, want)
	}
	// 从新到旧交(3、2、1、0):整批 4 条被拒 → 前 2 条被拒 → 第 1 条交成 → 第 2 条单条被拒 → 后 2 条交成。
	var done []int
	for _, p := range atImport {
		if p.Phase != "" || p.Total != 4 {
			t.Fatalf("progress seen when submitting = %+v", atImport)
		}
		done = append(done, p.Done)
	}
	if want := []int{0, 0, 0, 1, 2}; !reflect.DeepEqual(done, want) {
		t.Fatalf("done seen at each import = %v, want %v", done, want)
	}
}

// ListenBrainz → Last.fm:智能档下每首取写法可能联网,进度每取完一首就报,不等一批 50 首交完。假 Last.fm 编目在收到每个请求时
// 读进度文件:判第 k 首(按发送顺序)时看到 done = k;交的时候已是整批的条数。
func TestListenSyncToLastfmReportsEachSongWhileResolvingTags(t *testing.T) {
	e := setUpListenSync(t)
	setMatch(t, lastfmMatchSmart, true, true, false)
	responses := map[string]probeResp{}
	for i := 0; i < 3; i++ {
		title := fmt.Sprint("Song ", i)
		e.lb.add(syncAt(300+10*i), "A", title, "Pano Scrobbler", "")
		responses[infoKey("A", title)] = probeResp{body: notFoundJSON}
	}
	col, cs := newCatalogServer(t, responses)
	e.t.lfm.catalog = col
	seen := map[string]int{}
	inner := cs.srv.Config.Handler
	cs.srv.Config.Handler = http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var p listenSyncProgress
		if b, err := os.ReadFile(listenSyncProgressPath); err == nil && json.Unmarshal(b, &p) == nil {
			if tr := r.URL.Query().Get("track"); tr != "" {
				cs.mu.Lock()
				seen[lastfmEndpointDecode(tr)] = p.Done
				cs.mu.Unlock()
			}
		}
		inner.ServeHTTP(w, r)
	})
	var atPost []int
	e.lfm.onPost = func() {
		var p listenSyncProgress
		if b, err := os.ReadFile(listenSyncProgressPath); err == nil && json.Unmarshal(b, &p) == nil {
			atPost = append(atPost, p.Done)
		}
	}
	out := e.run(listenSyncLBToLFM, false)
	if out.Accepted != 3 {
		t.Fatalf("run: %+v", out)
	}
	cs.mu.Lock()
	defer cs.mu.Unlock()
	var done []int
	for _, d := range seen {
		done = append(done, d)
	}
	sort.Ints(done)
	if len(seen) != 3 || !reflect.DeepEqual(done, []int{0, 1, 2}) {
		t.Fatalf("done seen while resolving each song = %v, want one song each at 0, 1, 2", seen)
	}
	if !reflect.DeepEqual(atPost, []int{3}) {
		t.Fatalf("done seen when the batch is sent = %v, want [3]", atPost)
	}
}

// planListenSync:往 ListenBrainz 搬时,早于它收的最早时刻(lbMinListenedAt)的不算候选、另外数着;正好那一秒的照搬。
// 往 Last.fm 搬不看这道下限(另有两周的期限)。
func TestPlanListenSyncSkipsTooEarlyForListenBrainz(t *testing.T) {
	from := []syncListen{{UTS: 60, Artist: "A", Title: "a"}, {UTS: lbMinListenedAt - 1, Artist: "A", Title: "b"},
		{UTS: lbMinListenedAt, Artist: "A", Title: "c"}, {UTS: syncAt(500), Artist: "A", Title: "d"}}
	p := planListenSync(listenSyncPlanInput{Dir: listenSyncLFMToLB, From: from, ToReadable: true, Now: syncNow})
	if len(p.Send) != 2 || p.Send[0].Title != "c" || p.Undated != 2 {
		t.Fatalf("lfm2lb: %+v", p)
	}
	p = planListenSync(listenSyncPlanInput{Dir: listenSyncLBToLFM, From: from, ToReadable: true, Now: syncNow, MaxAge: backfillMaxAge})
	if p.Undated != 0 || p.TooOld != 3 || len(p.Send) != 1 {
		t.Fatalf("lb2lfm: %+v", p)
	}
}
