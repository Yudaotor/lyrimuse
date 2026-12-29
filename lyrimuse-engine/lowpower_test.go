package main

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"regexp"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// withLowPower 把低电量模式置成 on,测完关掉。
func withLowPower(t *testing.T, on bool) {
	t.Helper()
	lowPower.set(on)
	t.Cleanup(func() { lowPower.set(false) })
}

// parkedCtx:一有人在它上面等(调了 Done)就取消的 ctx,没人等时 Err 一直是 nil。低电量时该停在这一条之前的循环拿它同步跑:
// 停住了就当场返回,没停就会去做这一条。
type parkedCtx struct {
	context.Context
	once   sync.Once
	done   chan struct{}
	onPark func() // 停住那一刻调一次
}

func newParkedCtx() *parkedCtx {
	return &parkedCtx{Context: context.Background(), done: make(chan struct{})}
}

func (c *parkedCtx) Done() <-chan struct{} {
	c.once.Do(func() {
		if c.onPark != nil {
			c.onPark()
		}
		close(c.done)
	})
	return c.done
}

func (c *parkedCtx) Err() error {
	select {
	case <-c.done:
		return context.Canceled
	default:
		return nil
	}
}

func eventually(t *testing.T, what string, ok func() bool) {
	t.Helper()
	for deadline := time.Now().Add(5 * time.Second); time.Now().Before(deadline); time.Sleep(time.Millisecond) {
		if ok() {
			return
		}
	}
	t.Fatalf("等不到:%s", what)
}

func TestLowPowerGate(t *testing.T) {
	var g lowPowerGate
	if g.on() || !g.wait(context.Background()) {
		t.Fatal("零值 = 没开,不等")
	}
	cancelled, cancel := context.WithCancel(context.Background())
	cancel()
	if g.wait(cancelled) {
		t.Fatal("没开、ctx 已取消:该回 false")
	}
	g.set(true)
	first := g.lifted()
	g.set(true)
	if g.lifted() != first {
		t.Fatal("已经开着再置一次开,等着的人不该换通道")
	}
	if g.wait(newParkedCtx()) {
		t.Fatal("开着时 ctx 取消该回 false")
	}
	// 关了马上又开:醒来要再看一次,不能放过去。
	g.set(false)
	g.set(true)
	select {
	case <-first:
	default:
		t.Fatal("关掉那一刻等着的人该被叫醒")
	}
	if g.wait(newParkedCtx()) {
		t.Fatal("又开了就接着等")
	}
	// 等着的人被叫醒时又开着:要回去接着等(第二次在 ctx 上等),不能放行。
	c := &countingCtx{Context: context.Background()}
	done := make(chan bool, 1)
	go func() { done <- g.wait(c) }()
	eventually(t, "开始等", func() bool { return c.waits.Load() > 0 })
	eventually(t, "醒来又接着等", func() bool {
		g.set(false)
		g.set(true)
		return c.waits.Load() > 1 || len(done) > 0
	})
	if len(done) > 0 {
		t.Fatal("关了马上又开,不该放行")
	}
	g.set(false)
	if !<-done {
		t.Fatal("关掉后该放行")
	}
}

// countingCtx 数在它上面等了几次。
type countingCtx struct {
	context.Context
	waits atomic.Int32
}

func (c *countingCtx) Done() <-chan struct{} {
	c.waits.Add(1)
	return c.Context.Done()
}

// 开没开跟着 App 写的状态走;字段缺失、App 不可用(没写、退出中)都当没开。
func TestLowPowerFollowsAppState(t *testing.T) {
	t.Cleanup(func() { noteAppReportedAd(snapshot{}, false); lowPower.set(false) })
	if !loadAppStateFixture(t, "low-power.json").LowPower || loadAppStateFixture(t, "paused-apple-music.json").LowPower {
		t.Fatal("样例的 low_power 没解对")
	}
	path := filepath.Join(t.TempDir(), "state.json")
	p := &poller{ctx: context.Background(), cfg: &config{}}
	p.app = &appPlayback{reader: newAppStateReader(path), judge: plainAppJudge()}
	seq := int64(0)
	poll := func(low bool, state string) bool {
		seq++
		rec := appSourceRec(os.Getpid(), seq, 1, "Song", time.Now())
		rec.LowPower = low
		if state != "" {
			rec.State = state
		}
		writeAppStateFile(t, path, rec)
		p.readAppPlayback()
		return lowPower.on()
	}
	if poll(false, "") {
		t.Fatal("没有这个字段:没开")
	}
	if !poll(true, "") {
		t.Fatal("low_power = true:开着")
	}
	// 状态过期(系统刚醒那一拍)说明不了关没关:开着的照旧开着。
	seq++
	stale := appSourceRec(os.Getpid(), seq, 1, "Song", time.Now())
	stale.LowPower, stale.WrittenAtMs = true, time.Now().Add(-time.Hour).UnixMilli()
	writeAppStateFile(t, path, stale)
	if p.readAppPlayback(); p.app.usedAvail != appStateStale || !lowPower.on() {
		t.Fatalf("状态过期时该沿用上一次的: %v %v", p.app.usedAvail, lowPower.on())
	}
	if poll(true, "exiting") {
		t.Fatal("App 在退出:当没开")
	}
	if !poll(true, "") {
		t.Fatal("App 回来了、还开着")
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if p.readAppPlayback(); lowPower.on() {
		t.Fatal("App 没在写:当没开")
	}
	// 只有 low_power 变了也算新内容,快速通道当场跑一轮,不等主节拍。
	a := appSourceRec(1, 1, 1, "Song", time.Now())
	b := a
	b.LowPower = true
	if sameAppStateContent(a, b) {
		t.Fatal("low_power 变了要算内容变了")
	}
}

// lowPowerSweep 起真的 startLyricsFillSweeper,只换掉跑一条的那一步。calls 按顺序记搜了谁。
type lowPowerSweep struct {
	mu             sync.Mutex
	calls          []string
	active, peak   int
	onRun          func(key string)
	cancelledInRun bool
}

func (s *lowPowerSweep) ran() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return slices.Clone(s.calls)
}

func startLowPowerSweep(t *testing.T, onRun func(key string)) *lowPowerSweep {
	t.Helper()
	s := &lowPowerSweep{onRun: onRun}
	dir := t.TempDir()
	due := time.Now().Add(-48 * time.Hour).Unix()
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{"a|1|": {TS: due}, "a|2|": {TS: due}, "a|3|": {TS: due}, "a|4|": {TS: due}, "a|5|": {TS: due}}))
	savedReq, savedStatus, savedFull := lyricsFillRequestPath, lyricsFillStatusPath, lyricsFullScanStatePath
	savedRun, savedWait := lyricsFillSweepRunOne, lyricsFillSweepWait
	lyricsFillRequestPath, lyricsFillStatusPath = filepath.Join(dir, "request.txt"), filepath.Join(dir, "status.json")
	setLyricsFullScanStatePath(filepath.Join(dir, "full.json"))
	lyricsFillSweepWait = func(context.Context, time.Duration) {}
	lyricsFillSweepRunOne = func(ctx context.Context, key string, _ bool) lyricsSweepOutcome {
		s.mu.Lock()
		s.calls = append(s.calls, key)
		s.active++
		s.peak = max(s.peak, s.active)
		s.mu.Unlock()
		if s.onRun != nil {
			s.onRun(key)
		}
		s.mu.Lock()
		s.active--
		s.cancelledInRun = s.cancelledInRun || ctx.Err() != nil
		s.mu.Unlock()
		return lyricsSweepOutcome{filled: true}
	}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() { startLyricsFillSweeper(ctx); close(done) }()
	t.Cleanup(func() {
		cancel()
		<-done
		eventually(t, "扫描收尾", func() bool { return !prefetchImportShouldYield() })
		lyricsFillSweepMu.Lock()
		lyricsFillSweepHeld, lyricsFillSweepParked = nil, false
		lyricsFillSweepMu.Unlock()
		select {
		case <-lyricsFillSweepReschedule:
		default:
		}
		lyricsFillRequestPath, lyricsFillStatusPath = savedReq, savedStatus
		setLyricsFullScanStatePath(savedFull)
		lyricsFillSweepRunOne, lyricsFillSweepWait = savedRun, savedWait
		lowPower.set(false)
	})
	return s
}

func heldLyricsFillKeys() []string {
	lyricsFillSweepMu.Lock()
	defer lyricsFillSweepMu.Unlock()
	return slices.Clone(lyricsFillSweepHeld)
}

// 自动补空:搜到第 2 条时开了低电量,那一条照常做完、不取消,不取第 3 条;来回快切不多起一轮;关掉后从第 3 条接着,每条只搜一次。
func TestLyricsFillSweepPausesInLowPowerAndResumes(t *testing.T) {
	s := startLowPowerSweep(t, func(key string) {
		if key == "a|2|" {
			lowPower.set(true)
		}
	})
	lyricsFillSweepReschedule <- 0
	eventually(t, "停下", func() bool { return len(heldLyricsFillKeys()) > 0 && !prefetchImportShouldYield() })
	if got := s.ran(); !reflect.DeepEqual(got, []string{"a|1|", "a|2|"}) {
		t.Fatalf("低电量时不该取下一首: %v", got)
	}
	if got := heldLyricsFillKeys(); !reflect.DeepEqual(got, []string{"a|3|", "a|4|", "a|5|"}) {
		t.Fatalf("没搜的要记下: %v", got)
	}
	status := string(mustRead(t, lyricsFillStatusPath))
	if !strings.Contains(status, `"running":false`) || !strings.Contains(status, `"done":2,"filled":2`) || strings.Contains(status, `"cancelled"`) {
		t.Fatalf("停下时进度该是收尾状态、正在做的那条算数、不算用户停的: %s", status)
	}
	for range 200 {
		lowPower.set(false)
		lowPower.set(true)
	}
	lowPower.set(false)
	eventually(t, "接着搜完", func() bool { return len(s.ran()) >= 5 && !prefetchImportShouldYield() })
	if got := s.ran(); !reflect.DeepEqual(got, []string{"a|1|", "a|2|", "a|3|", "a|4|", "a|5|"}) {
		t.Fatalf("该从停下的地方接着搜、每条一次: %v", got)
	}
	if s.peak != 1 || s.cancelledInRun {
		t.Fatalf("同一时刻只该有一轮(最多 %d)、正在做的不该被取消(%v)", s.peak, s.cancelledInRun)
	}
}

// 到点时就开着低电量:一条都不搜;这时用户点的那一轮照跑,也不被压着的自动那一轮挡住。
func TestLyricsFillSweepManualRunsInLowPower(t *testing.T) {
	lowPower.set(true)
	s := startLowPowerSweep(t, nil)
	lyricsFillSweepReschedule <- 0
	eventually(t, "定时器走过这一发", func() bool { return len(lyricsFillSweepReschedule) == 0 })
	runLyricsFillSweep(context.Background(), lyricsFillRequest{manual: true, keys: map[string]bool{"a|4|": true, "a|5|": true}})
	if got := s.ran(); !reflect.DeepEqual(got, []string{"a|4|", "a|5|"}) {
		t.Fatalf("低电量时只该跑用户点的: %v", got)
	}
	lowPower.set(false)
	eventually(t, "关掉后自动那一轮补上", func() bool { return len(s.ran()) >= 7 })
}

// readFillStatus 读进度文件;还没有这份文件时给零值。
func readFillStatus(t *testing.T) (s lyricsFillStatus) {
	t.Helper()
	data, err := os.ReadFile(lyricsFillStatusPath)
	if err != nil {
		return s
	}
	if err := json.Unmarshal(data, &s); err != nil {
		t.Fatalf("进度文件解不开: %v", err)
	}
	return s
}

// 自动那一轮跑到一半开了低电量:收尾那一份进度就带「暂停」,数照实;关掉后接着跑完,不再带。
func TestLyricsFillStatusPausedMidRoundAndResumes(t *testing.T) {
	var duringRun []bool
	startLowPowerSweep(t, func(key string) {
		if key == "a|2|" {
			lowPower.set(true)
		}
		duringRun = append(duringRun, readFillStatus(t).PausedLowPower)
	})
	lyricsFillSweepReschedule <- 0
	eventually(t, "停下", func() bool { return len(heldLyricsFillKeys()) > 0 && !prefetchImportShouldYield() })
	if s := readFillStatus(t); !s.PausedLowPower || s.Running || s.Manual || s.Done != 2 || s.Total != 5 {
		t.Fatalf("停下时该写明暂停: %+v", s)
	}
	lowPower.set(false)
	eventually(t, "接着跑完", func() bool { s := readFillStatus(t); return s.Done == 3 && !s.Running })
	if s := readFillStatus(t); s.PausedLowPower {
		t.Fatalf("关掉低电量后不该还是暂停: %+v", s)
	}
	if slices.Contains(duringRun, true) {
		t.Fatalf("跑着的时候不该写暂停: %v", duringRun)
	}
}

// 到点时就开着低电量、一轮都没跑过:照样写明暂停,不冒充有一轮跑完过。手动那一轮跑着时不写;它收尾后自动那几条还压着就接着写。
func TestLyricsFillStatusPausedBeforeFirstRound(t *testing.T) {
	lowPower.set(true)
	running := make(chan lyricsFillStatus, 8)
	startLowPowerSweep(t, func(string) { running <- readFillStatus(t) })
	lyricsFillSweepReschedule <- 0
	eventually(t, "写明暂停", func() bool { return readFillStatus(t).PausedLowPower })
	if s := readFillStatus(t); s.Running || s.FinishedAt != 0 || s.StartedAt != 0 {
		t.Fatalf("没跑过的不该写成跑过: %+v", s)
	}
	runLyricsFillSweep(context.Background(), lyricsFillRequest{manual: true, keys: map[string]bool{"a|4|": true}})
	if s := <-running; !s.Running || !s.Manual || s.PausedLowPower {
		t.Fatalf("手动在跑时不该写暂停: %+v", s)
	}
	if s := readFillStatus(t); !s.PausedLowPower || !s.Manual || s.Done != 1 {
		t.Fatalf("手动那一轮收尾后,自动那几条还停着: %+v", s)
	}
	lowPower.set(false)
	eventually(t, "关掉后跑完", func() bool { s := readFillStatus(t); return !s.Manual && s.FinishedAt != 0 && !s.PausedLowPower })
}

// 没有要搜的就不算暂停:自动补空跑完了、压着的都有词了、只剩没到重试时候的。没在等的(还没到点)也不算。
func TestLyricsFillAutoPausedNeedsRemaining(t *testing.T) {
	withLowPower(t, true)
	now := time.Now().Unix()
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		"a|due|":     {TS: time.Now().Add(-48 * time.Hour).Unix()},
		"a|backoff|": {TS: now, LyricsFillTS: now, LyricsFillCount: 3},
		"a|has|":     {Lyrics: bt("[00:01.00]x")},
	}))
	set := func(parked bool, held ...string) {
		lyricsFillSweepMu.Lock()
		lyricsFillSweepParked, lyricsFillSweepHeld = parked, held
		lyricsFillSweepMu.Unlock()
	}
	t.Cleanup(func() { set(false) })
	for _, c := range []struct {
		name   string
		parked bool
		held   []string
		want   bool
	}{
		{"没在等", false, nil, false},
		{"到点了在等,有该搜的", true, nil, true},
		{"压着的还没词", false, []string{"a|due|"}, true},
		{"压着的已经有词", true, []string{"a|has|"}, false},
		{"压着的没到重试时候", true, []string{"a|backoff|"}, false},
	} {
		set(c.parked, c.held...)
		if got := lyricsFillAutoPaused(); got != c.want {
			t.Errorf("%s: %v", c.name, got)
		}
	}
	set(true)
	lowPower.set(false)
	if lyricsFillAutoPaused() {
		t.Error("低电量没开时不算暂停")
	}
}

// 全量扫库是用户点的,低电量时照跑。
func TestLyricsFullScanIgnoresLowPower(t *testing.T) {
	withLowPower(t, true)
	calls, _ := stubLyricsFillSweep(t, func(context.Context, string) lyricsSweepOutcome { return lyricsSweepOutcome{} })
	saved := lyricsFullScanStatePath
	t.Cleanup(func() { setLyricsFullScanStatePath(saved) })
	setLyricsFullScanStatePath(filepath.Join(t.TempDir(), "full.json"))
	runLyricsFillSweepKeys(context.Background(), []string{"a", "b"}, true, 0, lyricsFillStatus{Running: true, Total: 2})
	if len(*calls) != 2 {
		t.Fatalf("全量扫库不该停: %v", *calls)
	}
}

// 后台补封面:补第 1 条时开了低电量,那一条做完、攒着的当场存盘,不补第 2 条;关掉后接着补,每条一次。
func TestCoverSweepPausesInLowPower(t *testing.T) {
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		"A|1|Al": {Lyrics: bt(coverSweepLyrics), DurationSecs: 180},
		"A|2|Bl": {Lyrics: bt(coverSweepLyrics), DurationSecs: 180},
	}))
	t.Cleanup(func() { lowPower.set(false) })
	calls, _ := withCoverSweepFakes(t, [][2]int32{{1, 0}}, func(key string) {
		if key == "A|1|Al" {
			lowPower.set(true)
		}
	})
	saves, savesAtPark := 0, -1
	coverSweepSave = func() { saves++ }
	ctx := newParkedCtx()
	ctx.onPark = func() { savesAtPark = saves }
	runCoverSweep(ctx)
	if len(*calls) != 1 || (*calls)[0].key != "A|1|Al" || savesAtPark != 1 {
		t.Fatalf("该补完第 1 条、停在第 2 条之前、停下时已经存过: %v,停下时存了 %d 次", *calls, savesAtPark)
	}
}

// 关掉后从第 2 条接着补,第 1 条不重补。
func TestCoverSweepResumesAfterLowPower(t *testing.T) {
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		"A|1|Al": {Lyrics: bt(coverSweepLyrics), DurationSecs: 180},
		"A|2|Bl": {Lyrics: bt(coverSweepLyrics), DurationSecs: 180},
	}))
	t.Cleanup(func() { lowPower.set(false) })
	calls, _ := withCoverSweepFakes(t, [][2]int32{{1, 0}}, func(key string) {
		if key == "A|1|Al" {
			lowPower.set(true)
		}
	})
	c := &countingCtx{Context: context.Background()}
	done := make(chan coverSweepPass, 1)
	go func() { done <- runCoverSweep(c) }()
	eventually(t, "停在第 2 条之前", func() bool { return c.waits.Load() > 0 })
	lowPower.set(false)
	pass := <-done
	if len(*calls) != 2 || (*calls)[1].key != "A|2|Bl" || pass.missed != 2 {
		t.Fatalf("该接着补第 2 条、每条一次: %v %+v", *calls, pass)
	}
}

// 逐条跑的几路后台活:低电量时停在这一条之前,一个请求都不发、一次 helper 都不起。
func TestBackgroundLoopsParkInLowPower(t *testing.T) {
	withLowPower(t, true)
	never := func(name string) { t.Helper(); t.Errorf("%s:低电量时不该做这一条", name) }
	now := time.Now()
	if _, ok := fetchAppleNames(newParkedCtx(), []string{"1"}, map[string]appleCatalogNames{}, now, 0, 0,
		func(context.Context, string, []string) (map[string]appleCatalogSong, bool) {
			never("Apple 名字")
			return nil, true
		}, func() {}); ok {
		t.Error("Apple 名字:没问完")
	}
	if _, ok := fetchNeteaseNames(newParkedCtx(), []string{"1"}, map[string]neteaseCatalogName{}, now, 0, 0,
		func(context.Context, []string) (map[string]neteaseCatalogName, bool) {
			never("网易云名字")
			return nil, true
		}, func() {}); ok {
		t.Error("网易云名字:没问完")
	}
	fetchMBRecordings(newParkedCtx(), []string{"1"}, map[string]mbISRCRecord{}, now, 0,
		func(context.Context, string) (mbISRCRecord, error) {
			never("MusicBrainz 录音")
			return mbISRCRecord{}, nil
		}, map[string]bool{}, func() {})
	apple := func(name string) func(context.Context, string, []string) (map[string]appleCatalogSong, bool) {
		return func(context.Context, string, []string) (map[string]appleCatalogSong, bool) {
			never(name)
			return nil, true
		}
	}
	runISRCSweepJobs(newParkedCtx(), []isrcSweepJob{{key: "k", askApple: true, storefront: "cn", appleID: "1"}}, isrcSweepDeps{apple: apple("ISRC")})
	appleCreditLinkSongs(newParkedCtx(), appleCreditLinkDeps{songsByID: apple("合作署名")}, map[string][2]string{"k": {"cn", "1"}}, 0)
	regenerateStoredRoma(newParkedCtx(), []storedRomaItem{{key: "k", lyrics: "x"}}, storedRomaRegeneration{label: "test",
		regenerate: func(storedRomaItem) (string, error) { never("读音重算"); return "", nil }})
	if waitBackgroundStart(newParkedCtx(), 0) {
		t.Error("低电量时后台活不该开工")
	}
	setupPrefetchImportTest(t, []string{`{"artist":"A","title":"One","album":"X"}`},
		func(context.Context, prefetchImportItem) prefetchImportOutcome {
			never("导入清单")
			return prefetchImportOutcome{}
		})
	runPrefetchImport(newParkedCtx())
}

// 重算读音:第 1 条做到一半开了低电量,关掉后接着第 2 条,两条的结果都写回。
func TestRegenerateStoredRomaResumesWithoutLosingResults(t *testing.T) {
	withTempLeanCache(t)
	enrichMu.Lock()
	enrichCache.set("A|1|", enrichEntry{Lyrics: bt("x1")})
	enrichCache.set("A|2|", enrichEntry{Lyrics: bt("x2")})
	enrichMu.Unlock()
	t.Cleanup(func() { lowPower.set(false) })
	var asked []string
	n, complete := regenerateStoredRoma(context.Background(), []storedRomaItem{{key: "A|1|", lyrics: "x1"}, {key: "A|2|", lyrics: "x2"}},
		storedRomaRegeneration{label: "test", regenerate: func(it storedRomaItem) (string, error) {
			asked = append(asked, it.key)
			if it.key == "A|1|" {
				lowPower.set(true)
				time.AfterFunc(20*time.Millisecond, func() { lowPower.set(false) })
			} else if lowPower.on() {
				t.Error("第 2 条该等低电量关掉")
			}
			return "r" + it.lyrics, nil
		}})
	if n != 2 || !complete || !reflect.DeepEqual(asked, []string{"A|1|", "A|2|"}) {
		t.Fatalf("两条都该写回、各问一次: %d %v %v", n, complete, asked)
	}
}

// withRomaSrcCleared 让这一条看起来没核过。
func withRomaSrcCleared(key string) {
	enrichMu.Lock()
	defer enrichMu.Unlock()
	e := enrichCache.at(key)
	e.LyricsRomaExportSrc, e.LyricsRomaExportRules = 0, 0
	enrichCache.set(key, e)
}

// 导出读音:低电量时全部那一遍不核,单首导出(播放、手改之后)照核。
func TestRefreshExportRomaLowPowerOnlySkipsFullPass(t *testing.T) {
	const key = "A|日本語|X"
	fx := withExportRomaFixture(t, enrichMapOf(map[string]enrichEntry{key: {Lyrics: bt("[00:01.00]君の名は"), LyricsRoma: bt("[00:01.00]kimi no na wa")}}))
	withLowPower(t, true)
	if _, paused := refreshExportRomaPass(context.Background(), nil); !paused || len(fx.asked) != 0 {
		t.Fatalf("低电量时全部那一遍不该问 helper、要报停在半路: %v %v", paused, fx.asked)
	}
	if exportRomaWaitAfter(true) != 0 || exportRomaWaitAfter(false) != exportRomaInterval {
		t.Fatal("停在半路的那一遍,低电量模式一关就该接着核;核完的照常隔一小时")
	}
	// 正常核完的那一遍里开了低电量,不算停在半路。
	fx.reply = func(exportRomaItem) exportRomaResult { lowPower.set(true); return exportRomaResult{Same: true} }
	lowPower.set(false)
	if _, paused := refreshExportRomaPass(context.Background(), nil); paused || len(fx.asked) != 1 || !lowPower.on() {
		t.Fatalf("核完了的不算停在半路: %v %v", paused, fx.asked)
	}
	fx.reply = func(exportRomaItem) exportRomaResult { return exportRomaResult{Same: true} }
	fx.asked = nil
	exportRomaSeenMu.Lock()
	exportRomaSeenBy = map[string]exportRomaSeen{}
	exportRomaSeenMu.Unlock()
	withRomaSrcCleared(key)
	refreshExportRoma(context.Background(), map[string]bool{key: true})
	if len(fx.asked) != 1 {
		t.Fatalf("单首照核: %v", fx.asked)
	}
}

// 歌词按实体同步:低电量时手改照样同步、不起重搜,常驻循环照样接用户的请求;关掉后自己接着搜。
func TestSongEntityShareHoldsSearchesInLowPower(t *testing.T) {
	setUpSongShareTest(t, enrichMapOf(map[string]enrichEntry{
		"A|Song|One": {DurationSecs: 200, ISRCs: []string{"USAAA1100001"}, Lyrics: bt(songShareLRC("a1")), LyricsSource: "qq"},
		"A|Song|Two": {DurationSecs: 200.1, ISRCs: []string{"USAAA1100001"}, Lyrics: bt(songShareLRC("a2")), LyricsSource: "kugou"},
		"C|Air|One":  {DurationSecs: 150, ISRCs: []string{"USAAA1100003"}, Lyrics: bt(songShareLRC("m")), LyricsSource: "manual", ManualLyrics: true},
		"C|Air|Two":  {DurationSecs: 150.1, ISRCs: []string{"USAAA1100003"}, Lyrics: bt(songShareLRC("c2")), LyricsSource: "qq"},
	}), true)
	withLowPower(t, true)
	songEntityHeld.Store(false)
	savedSearch, savedWait := searchShareRound, songShareWait
	songShareWait = func(context.Context, time.Duration) {}
	searched := make(chan bool, 8)
	searchShareRound = func(_ context.Context, key, artist, title, album string, dur float64) songShareRound {
		searched <- lowPower.on()
		return songShareRound{shareEvalRound: shareEvalRound{Key: key, Artist: artist, Title: title, Album: album, Duration: dur,
			Scored: []scoredLyricCandidateResult{{Source: "netease", Lyrics: songShareLRC("champ"), Score: 1200}}}, reached: true}
	}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	t.Cleanup(func() {
		cancel()
		<-done
		searchShareRound, songShareWait = savedSearch, savedWait
		songEntityHeld.Store(false)
	})
	go func() { startSongEntityShadow(ctx); close(done) }()
	requestSongEntityRebuild()
	eventually(t, "低电量时用户请的重建照做、重搜压着", songEntityHeld.Load)
	eventually(t, "手改同步过去", func() bool {
		enrichMu.Lock()
		defer enrichMu.Unlock()
		return enrichCache.at("C|Air|Two").LyricsEntityOrigin == "C|Air|One"
	})
	if len(searched) != 0 {
		t.Fatal("低电量时不该重搜")
	}
	lowPower.set(false)
	select {
	case on := <-searched:
		if on {
			t.Fatal("低电量还开着就搜了")
		}
	case <-time.After(5 * time.Second):
		t.Fatal("关掉后该接着搜")
	}
}

// 启动后第一次建表就被低电量压住:这期间关掉「共用歌词」,同步过的照样恢复,不用等关掉低电量模式。
func TestSongEntityShareOffTakesEffectInLowPower(t *testing.T) {
	setUpSongShareTest(t, enrichMapOf(map[string]enrichEntry{
		"C|Air|One": {DurationSecs: 150, ISRCs: []string{"USAAA1100003"}, Lyrics: bt(songShareLRC("m")), LyricsSource: "manual", ManualLyrics: true},
		"C|Air|Two": {DurationSecs: 150.1, ISRCs: []string{"USAAA1100003"}, Lyrics: bt(songShareLRC("c2")), LyricsSource: "qq"},
	}), true)
	withLowPower(t, true)
	songEntityHeld.Store(false)
	savedDelay, savedCheck := songEntityBuildDelay, songShareCheckInterval
	songEntityBuildDelay, songShareCheckInterval = time.Millisecond, 10*time.Millisecond
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	t.Cleanup(func() {
		cancel()
		<-done
		songEntityBuildDelay, songShareCheckInterval = savedDelay, savedCheck
		songEntityHeld.Store(false)
	})
	go func() { startSongEntityShadow(ctx); close(done) }()
	origin := func() string {
		enrichMu.Lock()
		defer enrichMu.Unlock()
		return enrichCache.at("C|Air|Two").LyricsEntityOrigin
	}
	eventually(t, "定时建表压着", songEntityHeld.Load)
	requestSongEntityRebuild()
	eventually(t, "用户请的重建把手改同步过去", func() bool { return origin() == "C|Air|One" })
	setFeatures(featureFlags{SongEntityShadow: true, LyricsAutoUpgrade: true})
	eventually(t, "关掉后恢复成自己那份", func() bool { return origin() == "" })
	if !lowPower.on() {
		t.Fatal("前提:低电量一直开着")
	}
}

// 实体表自己到点的全量建表低电量时不做、记下来;关掉后由常驻循环补一次。三处自动触发都要过这道闸,用户请的重建不过。
func TestSongEntityAutoRebuildHeldInLowPower(t *testing.T) {
	songEntityHeld.Store(false)
	t.Cleanup(func() { songEntityHeld.Store(false) })
	if songEntityHoldForLowPower() || songEntityHeld.Load() {
		t.Fatal("没开低电量不该压着")
	}
	withLowPower(t, true)
	if !songEntityHoldForLowPower() || !songEntityHeld.Load() {
		t.Fatal("低电量时该压着并记下")
	}
	src := string(mustRead(t, "songentitystore.go"))
	for _, want := range []string{
		"evidenceAt = nil\n\t\t\tif !features().SongEntityShadow {\n\t\t\t\tcontinue\n\t\t\t}\n\t\t\tif songEntityHoldForLowPower() {\n\t\t\t\tcontinue",
		"if full && songEntityHoldForLowPower() {\n\t\t\t\tcontinue",
		"timer.Reset(songEntityRebuildInterval)\n\t\t\tif songEntityHoldForLowPower() {",
	} {
		if !containsCode(src, want) {
			t.Errorf("songentitystore.go 缺 %q", want)
		}
	}
	if !containsCode(string(mustRead(t, "songentityshare.go")), "waitLowPowerOff(ctx)\n\t\t\tlyricsFullScanOne(ctx, k)") {
		t.Error("散落副本的后台重评也要等低电量关掉")
	}
}

// 常驻进程起的每一路都要归类:后台批量活看低电量模式,其余写进不停的名单。新加一路没归类就红。
func TestLongRunningJobsAreClassifiedForLowPower(t *testing.T) {
	keeps := map[string]string{
		"startLBRetryLoop": "补发收听", "startLfmRetryLoop": "补发收听", "startLyricSourceStats": "记账落盘",
		"startCompanionLaunchWatcher": "跟着播放器启动", "startEnrichCancelWatcher": "用户的请求", "startEnrichEditWatcher": "用户的请求",
		"startNotifyTestWatcher": "用户的请求", "startLyricsRematchWatcher": "用户的请求", "startPluginCoverWatcher": "界面在等",
		"startNeteaseEpisodesWatcher": "认正在放的", "startNeteaseIPadEpisodesWatcher": "认正在放的", "startKugouIPadQueueWatcher": "认正在放的",
		"startPodcastTranscriptWatcher": "正在放的单集", "startPodcastStreamWatcher": "正在放的单集", "startLyricPlugins": "来源加载", "startDirWatch": "事件叫醒",
	}
	call := regexp.MustCompile(`\b(start[A-Z]\w+)\(ctx\b`)
	files, err := filepath.Glob("*.go")
	if err != nil {
		t.Fatal(err)
	}
	src := map[string]string{}
	for _, f := range files {
		if !strings.HasSuffix(f, "_test.go") {
			src[f] = string(mustRead(t, f))
		}
	}
	seen := map[string]bool{}
	for _, f := range []string{"main.go", "poller.go"} {
		for _, m := range call.FindAllStringSubmatch(src[f], -1) {
			seen[m[1]] = true
		}
	}
	if len(seen) < 30 {
		t.Fatalf("只认出 %d 路,正则对不上了", len(seen))
	}
	for name := range seen {
		if keeps[name] != "" {
			continue
		}
		gated := false
		for _, s := range src {
			if strings.Contains(s, "\nfunc "+name+"(") {
				gated = strings.Contains(s, "waitLowPowerOff(") || strings.Contains(s, "waitBackgroundStart(") ||
					strings.Contains(s, "lowPower.on()")
			}
		}
		// 设备封面补传的起跑和循环不在一个文件。
		if name == "startArtworkSweep" {
			gated = strings.Contains(src["artworkrelay.go"], "waitLowPowerOff(")
		}
		if !gated {
			t.Errorf("%s 没归类:后台批量活要看低电量模式(lowpower.go),别的写进 keeps", name)
		}
	}
	// 正在放的、待播、手动触发、收听这几条路不看它。
	for _, f := range []string{"enrich.go", "upcoming.go", "albumprefetch.go", "translatestart.go", "translate.go", "lyricsrematch.go", "searchcli.go",
		"enrichedit.go", "lbretry.go", "lfmretry.go", "lyricsfullscan.go"} {
		if s := src[f]; s == "" || strings.Contains(s, "owPower") {
			t.Errorf("%s 不该看低电量模式", f)
		}
	}
}

// 全量扫库断网停下、又有低电量压着的补空:只排断网后那一次,不提前到一分钟后再撞一遍断网。
func TestLyricsFullScanOfflineKeepsItsDelayWithHeldKeys(t *testing.T) {
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{"a|1|": {}, "a|2|": {}}))
	stubLyricsFillSweep(t, func(context.Context, string) lyricsSweepOutcome { return lyricsSweepOutcome{offline: true} })
	savedFull, savedStatus := lyricsFullScanStatePath, lyricsFillStatusPath
	t.Cleanup(func() { setLyricsFullScanStatePath(savedFull); lyricsFillStatusPath = savedStatus })
	setLyricsFullScanStatePath(filepath.Join(t.TempDir(), "full.json"))
	lyricsFillStatusPath = filepath.Join(t.TempDir(), "status.json")
	setHeld := func(keys []string) {
		lyricsFillSweepMu.Lock()
		lyricsFillSweepHeld = keys
		lyricsFillSweepMu.Unlock()
	}
	setHeld([]string{"a|1|"})
	t.Cleanup(func() { setHeld(nil) })
	stop, done := make(chan struct{}), make(chan []time.Duration)
	go func() {
		var got []time.Duration
		for {
			select {
			case d := <-lyricsFillSweepReschedule:
				got = append(got, d)
			case <-stop:
				select {
				case d := <-lyricsFillSweepReschedule:
					got = append(got, d)
				default:
				}
				done <- got
				return
			}
		}
	}()
	runLyricsFillSweep(context.Background(), lyricsFillRequest{manual: true, full: true})
	close(stop)
	if got := <-done; !slices.Equal(got, []time.Duration{lyricsFullScanOfflineResumeDelay}) {
		t.Errorf("排了 %v", got)
	}
	if len(heldLyricsFillKeys()) != 1 {
		t.Error("压着的要留着,由那次之后接着搜")
	}
}
