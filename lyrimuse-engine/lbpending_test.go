package main

import (
	"context"
	"errors"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"testing"
	"time"
)

// ListenBrainz 那一路自己的规则:「提交收听到 ListenBrainz」开关、提交时点、短曲目开关(12 章决策 133)。
// Last.fm 那一路照旧;本地收听日志在 ListenBrainz 没收下时留底(M=1),两边都收下时不留。

type lbRulesEnv struct {
	p      *poller
	mirror *mirrorPollerEnv // 连着 Last.fm 时的假 Last.fm;nil = 没连
	lb     *fakeLBServer
	srv    *httptest.Server
}

func newLBRulesEnv(t *testing.T, lastfm bool, tracks ...snapshot) *lbRulesEnv {
	t.Helper()
	env := &lbRulesEnv{}
	if lastfm {
		env.mirror = newMirrorPoller(t, func() (string, error) { return acceptedOne, nil })
		env.p = env.mirror.p
	} else {
		env.p = &poller{}
	}
	setUpLBBackfill(t)
	withLBReceiptsFile(t)
	withLBStatusFiles(t)
	resetLiveConfigForTest(t)
	keys := make([]string, 0, len(tracks))
	for _, s := range tracks {
		keys = append(keys, enrichKey(s.Artist, s.Title, s.Album))
	}
	suppressEnrichResolveForTest(t, keys...)
	fake, srv := newFakeLBServer(t)
	env.lb, env.srv = fake, srv
	env.p.ctx, env.p.cfg = context.Background(), &config{}
	env.p.lb = &lbClient{root: srv.URL, token: "tok", hc: srv.Client()}
	env.p.submitDoneCh = make(chan submitOutcome, 4)
	env.p.announceDoneCh = make(chan announceOutcome, 4)
	return env
}

func lbRulesTrack(title string) snapshot {
	return snapshot{Title: title, Artist: "歌手甲", Album: "专辑乙", Bundle: "com.apple.Music", Duration: 200}
}

func lbRulesSession(meta snapshot, played float64) *playSession {
	return &playSession{key: meta.key(), meta: meta, startedAt: time.Now().Add(-3 * time.Minute), playedSecs: played}
}

// lbPosts:假 ListenBrainz 收到的提交次数(single / import 都算)。
func (e *lbRulesEnv) lbPosts() int {
	e.lb.mu.Lock()
	defer e.lb.mu.Unlock()
	return e.lb.imports
}

func (e *lbRulesEnv) lbStored(uts int64, title string) bool {
	e.lb.mu.Lock()
	defer e.lb.mu.Unlock()
	return e.lb.stored[strconv.FormatInt(uts, 10)+"|"+title]
}

// applyNextSubmit 等一个提交结果回来,在测试协程里当主循环处理掉。
func (e *lbRulesEnv) applyNextSubmit(t *testing.T) {
	t.Helper()
	select {
	case r := <-e.p.submitDoneCh:
		e.p.applySubmitOutcome(r)
	case <-time.After(3 * time.Second):
		t.Fatal("ListenBrainz 提交结果没回来")
	}
}

func (e *lbRulesEnv) waitLastfm(t *testing.T) {
	t.Helper()
	if err := os.WriteFile(lastfmStatusPath, []byte(`{}`), 0o644); err != nil {
		t.Fatal(err)
	}
}

func (e *lbRulesEnv) lastfmDone(t *testing.T) {
	t.Helper()
	waitFor(t, "Last.fm 镜像跑完", func() bool {
		_, err := os.Stat(lastfmStatusPath)
		return os.IsNotExist(err)
	})
	if n := e.mirror.requests.Load(); n != 1 {
		t.Fatalf("Last.fm 该照常交 1 次,实际 %d", n)
	}
}

// 连着 Last.fm、ListenBrainz 暂停:实时提交、正在播放、待重发队列一个请求都不发,Last.fm 照交;本地收听日志留一行 M=1、
// 不带 B(Last.fm 回填不补它)。补交本机记录不看开关(同 Last.fm 回填,12 章决策 158):暂停中照样交上,补过的不再列,
// 待重发队列不碰;打开之后也没有可补的。
func TestLBPausedWithLastfmKeepsLocalRowAndStillBackfills(t *testing.T) {
	track := lbRulesTrack("暂停中")
	env := newLBRulesEnv(t, true, track)
	env.waitLastfm(t)
	setFeatureForTest(t, func(f *featureFlags) { f.ListenBrainzPaused = true })
	s := lbRulesSession(track, 120)
	uts := s.startedAt.Unix()

	env.p.submitSingleAsync(s, s.meta, uts)
	env.lastfmDone(t)
	if !s.listenSent || s.submitting || s.lbPending != nil || s.lbAccepted {
		t.Fatalf("暂停时这一首照常收尾:listenSent=%v submitting=%v lbPending=%v lbAccepted=%v",
			s.listenSent, s.submitting, s.lbPending != nil, s.lbAccepted)
	}
	rows := readListenLog()
	if len(rows) != 1 || rows[0].T != "l" || rows[0].M != 1 || rows[0].B != 0 || rows[0].UTS != uts || rows[0].TI != "暂停中" {
		t.Fatalf("暂停时本地留一行 M=1、不带 B,got %+v", rows)
	}
	if pending, _ := pendingBackfillListens(time.Now(), ""); len(pending) != 0 {
		t.Fatalf("Last.fm 已经交过,回填不该补它: %+v", pending)
	}

	if err := env.p.lb.submit(context.Background(), "playing_now", 0, lbMeta(s.meta)); !errors.Is(err, errLBSubmitPaused) {
		t.Fatalf("暂停时正在播放该被挡下,err=%v", err)
	}
	enqueueLBRetry(uts-600, lbMeta(s.meta))
	processLBRetry(context.Background(), func(ctx context.Context, at int64, m lbTrackMeta) error {
		return env.p.lb.submit(ctx, "single", at, m)
	})
	queuedRetries := func() int {
		lbRetryMu.Lock()
		defer lbRetryMu.Unlock()
		return len(loadLBRetryLocked())
	}
	if n := queuedRetries(); n != 1 {
		t.Fatalf("暂停时待重发队列原样留着,剩 %d 条", n)
	}
	if n := env.lbPosts(); n != 0 {
		t.Fatalf("暂停时实时提交、正在播放、待重发都不该发,收到 %d", n)
	}

	if got := pendingLBBackfillListens(); len(got) != 1 || got[0].UTS != uts {
		t.Fatalf("暂停时补交清单里该有这一条,got %+v", got)
	}
	if out := runLBBackfill(context.Background(), lbTarget(env.srv), false); out.Accepted != 1 || out.AbortedReason != "" {
		t.Fatalf("暂停时补交该照常交上 1 条: %+v", out)
	}
	if !env.lbStored(uts, "暂停中") || env.lbPosts() != 1 {
		t.Fatalf("补交之后 ListenBrainz 上该有这一条、只收到这一次提交,收到 %d", env.lbPosts())
	}
	if !lbSubmitPaused() || queuedRetries() != 1 {
		t.Fatalf("补交不改开关、不碰待重发队列:paused=%v queued=%d", lbSubmitPaused(), queuedRetries())
	}
	if got := pendingLBBackfillListens(); len(got) != 0 {
		t.Fatalf("补过的不该再列: %+v", got)
	}

	setFeatureForTest(t, func(f *featureFlags) { f.ListenBrainzPaused = false })
	if out := runLBBackfill(context.Background(), lbTarget(env.srv), false); out.Eligible != 0 || out.Accepted != 0 {
		t.Fatalf("打开之后没有可补的: %+v", out)
	}
}

// 两边都收下:本地收听日志一行不写(跟加开关之前一样)。
func TestLBAndLastfmBothAcceptedWritesNoLocalRow(t *testing.T) {
	track := lbRulesTrack("都收下")
	env := newLBRulesEnv(t, true, track)
	env.waitLastfm(t)
	s := lbRulesSession(track, 120)
	uts := s.startedAt.Unix()

	env.p.submitSingleAsync(s, s.meta, uts)
	env.applyNextSubmit(t)
	env.lastfmDone(t)
	if !s.listenSent || !s.lbAccepted || s.lbPending != nil {
		t.Fatalf("LB 收下:listenSent=%v lbAccepted=%v lbPending=%v", s.listenSent, s.lbAccepted, s.lbPending != nil)
	}
	if !env.lbStored(uts, "都收下") {
		t.Fatal("ListenBrainz 该收到这一条")
	}
	if rows := readListenLog(); len(rows) != 0 {
		t.Fatalf("两边都收下不该写本地收听日志,got %+v", rows)
	}
}

// 没连 Last.fm、ListenBrainz 暂停:给 Last.fm 兜底的那一行(不带 M)照写,ListenBrainz 那一路不再另记;补交照样认它。
func TestLBPausedWithoutLastfmKeepsSingleRow(t *testing.T) {
	track := lbRulesTrack("没连")
	env := newLBRulesEnv(t, false, track)
	setFeatureForTest(t, func(f *featureFlags) { f.ListenBrainzPaused = true })
	s := lbRulesSession(track, 120)
	uts := s.startedAt.Unix()
	env.p.submitSingleAsync(s, s.meta, uts)
	rows := readListenLog()
	if len(rows) != 1 || rows[0].M != 0 || rows[0].B != 0 || rows[0].UTS != uts {
		t.Fatalf("没连 Last.fm 时只该有给它兜底的那一行,got %+v", rows)
	}
	setFeatureForTest(t, func(f *featureFlags) { f.ListenBrainzPaused = false })
	if got := pendingLBBackfillListens(); len(got) != 1 {
		t.Fatalf("补交清单该认这一行,got %+v", got)
	}
}

// ListenBrainz 的提交时点更严:官方阈值一到 Last.fm 那一路照交、会话收尾(listenSent),LB 那一条挂到会话上;
// 播到点才交,交上之后给 Last.fm 兜底的那一行补一个 "b",补交不再交它。
func TestLBScrobblePointDefersOnlyListenBrainz(t *testing.T) {
	track := lbRulesTrack("九成")
	env := newLBRulesEnv(t, false, track)
	setFeatureForTest(t, func(f *featureFlags) { f.ListenBrainzScrobblePoint = scrobblePoint90 })
	s := lbRulesSession(track, 100)
	uts := s.startedAt.Unix()

	env.p.submitSingleAsync(s, s.meta, uts)
	if !s.listenSent || s.lbPending == nil || s.submitting || env.lbPosts() != 0 {
		t.Fatalf("没到 LB 的点:listenSent=%v lbPending=%v submitting=%v posts=%d", s.listenSent, s.lbPending != nil, s.submitting, env.lbPosts())
	}
	if rows := readListenLog(); len(rows) != 1 || rows[0].M != 0 {
		t.Fatalf("Last.fm 那一路(没连 → 兜底一行)照常,got %+v", rows)
	}
	s.playedSecs = 179
	if env.p.settleLBPending(s, time.Now()) {
		t.Fatal("89.5% 不该交")
	}
	s.playedSecs = 180
	if !env.p.settleLBPending(s, time.Now()) || !s.submitting {
		t.Fatal("90% 该交")
	}
	env.applyNextSubmit(t)
	if s.lbPending != nil || !s.lbAccepted || s.submitting || !env.lbStored(uts, "九成") {
		t.Fatalf("交上之后:lbPending=%v lbAccepted=%v submitting=%v", s.lbPending != nil, s.lbAccepted, s.submitting)
	}
	if got := pendingLBBackfillListens(); len(got) != 0 {
		t.Fatalf("LB 收下之后补交不该再列: %+v", got)
	}
	if env.p.settleLBPending(s, time.Now()) {
		t.Fatal("交过的不该再交")
	}
}

// 「曲终」档、中途切掉:LB 不交,记一行 "bn",给 Last.fm 兜底的那一行补交 ListenBrainz 时也不交。放完的照交。
func TestLBScrobblePointEndSkipsCutTrack(t *testing.T) {
	cutTrack, doneTrack := lbRulesTrack("切掉"), lbRulesTrack("放完")
	env := newLBRulesEnv(t, false, cutTrack, doneTrack)
	setFeatureForTest(t, func(f *featureFlags) { f.ListenBrainzScrobblePoint = scrobblePointEnd })
	now := time.Now()

	cut := lbRulesSession(cutTrack, 150)
	cut.lastPlaying, cut.lastPos, cut.lastPosAt = true, 150, now.Add(-2*time.Second)
	env.p.submitSingleAsync(cut, cut.meta, cut.startedAt.Unix())
	env.p.sess = cut
	env.p.finalize(now)
	if cut.endedNaturally || cut.submitting || env.lbPosts() != 0 {
		t.Fatalf("中途切歌不该交:natural=%v submitting=%v posts=%d", cut.endedNaturally, cut.submitting, env.lbPosts())
	}
	if got := pendingLBBackfillListens(); len(got) != 0 {
		t.Fatalf("没到 LB 的点,补交不该列它: %+v", got)
	}
	if pending, _ := pendingBackfillListens(time.Now(), ""); len(pending) != 1 {
		t.Fatalf("Last.fm 那一路(官方规则)照常留着回填: %+v", pending)
	}

	done := lbRulesSession(doneTrack, 150)
	done.startedAt = now.Add(-4 * time.Minute)
	done.lastPlaying, done.lastPos, done.lastPosAt = true, 197, now.Add(-5*time.Second)
	env.p.submitSingleAsync(done, done.meta, done.startedAt.Unix())
	env.p.sess = done
	env.p.finalize(now)
	if !done.endedNaturally || !done.submitting {
		t.Fatalf("放到结尾该交:natural=%v submitting=%v", done.endedNaturally, done.submitting)
	}
	env.applyNextSubmit(t)
	if !env.lbStored(done.startedAt.Unix(), "放完") {
		t.Fatal("放完的该交上")
	}
}

// 短曲目两路各看各的:LB 的开关开着、Last.fm 的关着时,短曲目只交 ListenBrainz;反过来只交 Last.fm(本地兜底一行)。
func TestShortTrackSplitPerService(t *testing.T) {
	short := lbRulesTrack("二十秒")
	short.Duration = 20
	env := newLBRulesEnv(t, false, short)

	setFeatureForTest(t, func(f *featureFlags) { f.ScrobbleShortTracks, f.ListenBrainzShortTracks = false, true })
	s := lbRulesSession(short, 15)
	env.p.submitSingleAsync(s, s.meta, s.startedAt.Unix())
	env.applyNextSubmit(t)
	if !env.lbStored(s.startedAt.Unix(), "二十秒") || !s.lastfmSettled || len(readListenLog()) != 0 {
		t.Fatalf("只开 LB 的:LB 该交、Last.fm 不交也不兜底,settled=%v log=%+v", s.lastfmSettled, readListenLog())
	}

	setFeatureForTest(t, func(f *featureFlags) { f.ScrobbleShortTracks, f.ListenBrainzShortTracks = true, false })
	s2 := lbRulesSession(short, 15)
	s2.startedAt = s.startedAt.Add(-time.Minute)
	env.p.submitSingleAsync(s2, s2.meta, s2.startedAt.Unix())
	if s2.submitting || env.lbPosts() != 1 {
		t.Fatalf("只开 Last.fm 的:LB 不该再收到,posts=%d", env.lbPosts())
	}
	if rows := readListenLog(); len(rows) != 1 || rows[0].M != 0 || rows[0].UTS != s2.startedAt.Unix() {
		t.Fatalf("Last.fm 那一路(没连 → 兜底一行)照常,got %+v", rows)
	}
	if got := pendingLBBackfillListens(); len(got) != 0 {
		t.Fatalf("LB 的短曲目开关关着,补交不该列它: %+v", got)
	}
}

// 重启前 ListenBrainz 那一条还挂着等时点:续接回来照原来的开播时刻接着挂,到点交。
func TestSessionResumeKeepsPendingLBListen(t *testing.T) {
	setFeatureForTest(t, func(f *featureFlags) { f.ListenBrainzScrobblePoint = scrobblePoint90 })
	at := handleClock()
	song := handleSong("浮夸", 0, time.Time{})
	p := resumePoller(t, song)
	r := resumeRecord(song, at, 130, 120, 120, true)
	r.LBPending = true
	p.resume = r
	handleTick(p, at(0), handleSong("浮夸", 125, at(0)))
	if p.sess.lbPending == nil || p.sess.lbPending.startedAt != at(-130).Unix() || p.sess.submitting {
		t.Fatalf("续接回来 LB 那一条该接着挂: pending=%v submitting=%v", p.sess.lbPending != nil, p.sess.submitting)
	}
	saved := sessionResumePath
	sessionResumePath = filepath.Join(t.TempDir(), "session-resume.json")
	t.Cleanup(func() { sessionResumePath = saved })
	p.saveSessionResume(at(1))
	if back := takeSessionResume(sessionResumePath); back == nil || !back.LBPending {
		t.Fatalf("退出时 LB 那一条还挂着,续接记录该带上: %+v", back)
	}
	for s := 5; s <= 60; s += 5 {
		handleTick(p, at(s), handleSong("浮夸", float64(125+s), at(s)))
	}
	got, ok := p.submitsInflight[p.sess]
	if !ok || !got.lbOnly || got.startedAt != at(-130).Unix() {
		t.Fatalf("到 90%% 该按原来的开播时刻交 LB: inflight=%v %+v played=%v", ok, got, p.sess.playedSecs)
	}
}

// 没连 ListenBrainz(没令牌)、连着 Last.fm:Last.fm 收下,本地留一行 M=1 给连上之后补交。
func TestLBWithoutTokenKeepsLocalRow(t *testing.T) {
	track := lbRulesTrack("没令牌")
	env := newLBRulesEnv(t, true, track)
	env.waitLastfm(t)
	env.p.lb.token = ""
	s := lbRulesSession(track, 120)
	uts := s.startedAt.Unix()
	env.p.submitSingleAsync(s, s.meta, uts)
	env.applyNextSubmit(t)
	env.lastfmDone(t)
	rows := readListenLog()
	if len(rows) != 1 || rows[0].M != 1 || rows[0].B != 0 || rows[0].UTS != uts || s.lbAccepted || env.lbPosts() != 0 {
		t.Fatalf("没令牌:本地留一行 M=1,got %+v lbAccepted=%v posts=%d", rows, s.lbAccepted, env.lbPosts())
	}
}

// 退出兜底:过了门槛还没交的那一首当场同步交 ListenBrainz;暂停时不交,本地那一行留着给打开后补交。
func TestFlushSessionOnExitSubmitsListenBrainz(t *testing.T) {
	for _, paused := range []bool{false, true} {
		t.Run(map[bool]string{false: "照常", true: "暂停"}[paused], func(t *testing.T) {
			track := lbRulesTrack("退出")
			env := newLBRulesEnv(t, false, track)
			setFeatureForTest(t, func(f *featureFlags) { f.ListenBrainzPaused = paused })
			s := lbRulesSession(track, 150)
			env.p.sess = s
			env.p.exitFlushCtx = context.Background()
			env.p.flushSessionOnExit(env.p.exitFlushCtx)
			uts := s.listenStart().Unix()
			if paused {
				if env.lbPosts() != 0 {
					t.Fatalf("暂停时退出兜底不该交,交了 %d 次", env.lbPosts())
				}
				setFeatureForTest(t, func(f *featureFlags) { f.ListenBrainzPaused = false })
				if got := pendingLBBackfillListens(); len(got) != 1 || got[0].UTS != uts {
					t.Fatalf("打开后补交该列它: %+v", got)
				}
				return
			}
			if !env.lbStored(uts, "退出") || !s.listenSent {
				t.Fatalf("退出兜底该同步交上:listenSent=%v", s.listenSent)
			}
			if got := pendingLBBackfillListens(); len(got) != 0 {
				t.Fatalf("交上了,补交不该再列: %+v", got)
			}
		})
	}
}

// 同一次收听的 M=1 行和不带 M 的行,不管先后都以不带 M 的为准(Last.fm 还要补);只有 M=1 行时 Last.fm 不用补。
func TestFoldListenLogPlainRowOverridesLBOnlyRow(t *testing.T) {
	m := listenLogLine{T: "l", UTS: 100, TI: "歌", AR: "人", M: 1, P: "com.apple.Music"}
	plain := listenLogLine{T: "l", UTS: 100, TI: "歌", AR: "人"}
	for name, lines := range map[string][]listenLogLine{"M 在前": {m, plain}, "M 在后": {plain, m}} {
		f := foldListenLog(lines)
		if f.listens[100].M != 0 || f.submitted[100] {
			t.Errorf("%s:该以不带 M 的为准、Last.fm 还要补,got %+v submitted=%v", name, f.listens[100], f.submitted[100])
		}
		if name == "M 在前" && f.listens[100].P != "com.apple.Music" {
			t.Errorf("%s:不带 M 的那一行没记播放器时沿用 M 行的,got %q", name, f.listens[100].P)
		}
	}
	if f := foldListenLog([]listenLogLine{m}); !f.submitted[100] {
		t.Error("只有 M=1 行:Last.fm 不用补")
	}
}
