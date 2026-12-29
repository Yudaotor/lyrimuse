package main

import (
	"context"
	"errors"
	"math/rand/v2"
	"net/http"
	"slices"
	"strings"
	"testing"
	"time"
)

// withMBIdleClock 给没人在等的那套节奏换上假时钟:等多久记下来、时钟往前拨,不真等。
func withMBIdleClock(t *testing.T) (p *mbIdlePace, now *time.Time, slept *[]time.Duration) {
	t.Helper()
	savedPace, savedInterval := mbIdle, mbIdleInterval
	t.Cleanup(func() { mbIdle, mbIdleInterval = savedPace, savedInterval })
	mbIdleInterval = 8 * time.Second
	clock := time.Unix(2_000_000_000, 0)
	now, slept = &clock, new([]time.Duration)
	p = &mbIdlePace{now: func() time.Time { return clock }, sleep: func(ctx context.Context, d time.Duration) bool {
		*slept = append(*slept, d)
		clock = clock.Add(d)
		return ctx.Err() == nil
	}}
	mbIdle = p
	return p, now, slept
}

func mbBusyErr() error {
	return &mbStatusError{status: http.StatusServiceUnavailable, retryAfter: time.Second}
}

func mbPatientCtx() context.Context {
	return withMBPatient(withBackgroundOutbound(context.Background()))
}

func TestMBUnattended(t *testing.T) {
	bg := withBackgroundOutbound(context.Background())
	for name, c := range map[string]struct {
		ctx  context.Context
		want bool
	}{
		"正在放的":   {context.Background(), false},
		"待播队列":   {withPlayerQueueTrack(bg), false},
		"用户点的整批": {withBackgroundOutbound(withMBAttended(context.Background())), false},
		"自动补空":   {withOtherTrackRound(bg), true},
		"整批补录音":  {withMBPatient(bg), true},
	} {
		if got := mbUnattended(c.ctx); got != c.want {
			t.Errorf("%s: %v, want %v", name, got, c.want)
		}
	}
}

// 连着被拒第 3 次起翻倍、封顶 256 秒;问成一次退两级,404 也算问成;调用方取消的不算。
func TestMBIdlePaceStretchesAndRecovers(t *testing.T) {
	p, _, slept := withMBIdleClock(t)
	ctx := mbPatientCtx()
	step := func(err error) {
		if e := p.take(ctx); e != nil {
			t.Fatal(e)
		}
		p.note(err)
	}
	for range 10 {
		step(mbBusyErr())
	}
	for range 2 {
		step(nil)
	}
	step(context.Canceled)
	step(&mbStatusError{status: http.StatusNotFound})
	step(nil)
	want := []time.Duration{8, 8, 16, 32, 64, 128, 256, 256, 256, 256, 64, 16, 16, 8}
	for i := range want {
		want[i] *= time.Second
	}
	if !slices.Equal(*slept, want) {
		t.Errorf("间隔 %v\nwant %v", *slept, want)
	}
}

// 一小时的总量:对方一直忙不超过 300,平常那样拒六成不超过 300,完全不忙不超过 600。
func TestMBIdlePaceHourlyTotals(t *testing.T) {
	for _, c := range []struct {
		name     string
		reject   float64
		min, max int
	}{{"一直拒", 1, 10, 30}, {"拒六成", 0.6, 60, 300}, {"不拒", 0, 400, 600}} {
		p, now, _ := withMBIdleClock(t)
		rng := rand.New(rand.NewPCG(1, 2))
		const hours = 50
		n := 0
		for end := now.Add(hours * time.Hour); now.Before(end); n++ {
			p.take(mbPatientCtx())
			var err error
			if rng.Float64() < c.reject {
				err = mbBusyErr()
			}
			p.note(err)
		}
		if got := n / hours; got < c.min || got > c.max {
			t.Errorf("%s: 每小时 %d 次, want %d~%d", c.name, got, c.min, c.max)
		}
	}
}

// 不能等的(补空扫描带出来的别名查询)当场给几次,用完就放弃,从不等;用掉的由整批补录音往后让。
func TestMBIdlePaceBurstForImpatient(t *testing.T) {
	p, _, slept := withMBIdleClock(t)
	bg := withBackgroundOutbound(context.Background())
	for i := range mbIdleBurst {
		if err := p.take(bg); err != nil {
			t.Fatalf("第 %d 次: %v", i+1, err)
		}
	}
	if err := p.take(bg); !errors.Is(err, errHostGuarded) || len(*slept) != 0 {
		t.Fatalf("用完当场放弃: %v 等了 %v", err, *slept)
	}
	p.take(mbPatientCtx())
	if want := []time.Duration{mbIdleBurst * 8 * time.Second}; !slices.Equal(*slept, want) {
		t.Errorf("补录音往后让: %v, want %v", *slept, want)
	}
}

// 后台在等长间隔时,有人在等的请求不排它后面;低电量模式在等的时候打开了,等完也不发。
func TestMBForegroundPassesWaitingBackground(t *testing.T) {
	withoutMBThrottle(t)
	useTempSharedCooldown(t)
	p, _, _ := withMBIdleClock(t)
	advance := p.sleep
	waiting, release := make(chan struct{}), make(chan struct{})
	p.sleep = func(ctx context.Context, d time.Duration) bool {
		close(waiting)
		<-release
		return advance(ctx, d)
	}
	if err := musicbrainzThrottle(mbPatientCtx()); err != nil {
		t.Fatal(err)
	}
	parked := &countingCtx{Context: mbPatientCtx()}
	done := make(chan error, 1)
	go func() { done <- musicbrainzThrottle(parked) }()
	<-waiting
	if !musicbrainzRateMu.TryLock() {
		t.Fatal("后台等间隔时不该占着限速锁")
	}
	musicbrainzRateMu.Unlock()
	if err := musicbrainzThrottle(context.Background()); err != nil {
		t.Fatal(err)
	}
	withLowPower(t, true)
	close(release)
	eventually(t, "低电量时停在发之前", func() bool { return parked.waits.Load() > 0 })
	select {
	case err := <-done:
		t.Fatalf("低电量时不该发: %v", err)
	default:
	}
	lowPower.set(false)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}

// 走真的请求路径:对方一直回 503,这一轮不停、每个号只问一次就让给下一个,缓过来之后全部问成。
func TestMBRecordingsSweepSurvivesOverload(t *testing.T) {
	answers := slices.Repeat([]string{"503/1"}, 20)
	sent, waited := withFakeMBServer(t, append(answers, "200")...)
	_, _, slept := withMBIdleClock(t)
	have := map[string]mbISRCRecord{}
	n := fetchMBRecordings(mbPatientCtx(), []string{"A", "B", "C"}, have, time.Unix(1, 0), 0, func(ctx context.Context, code string) (mbISRCRecord, error) {
		useTempSharedCooldown(t) // 代替共享窗口那一秒过去
		return askMBRecording(ctx, code)
	}, map[string]bool{}, func() {})
	if n != 3 || len(have) != 3 || *sent != 23 || len(*waited) != 0 {
		t.Errorf("问成 %d 个、发了 %d 次、当场重问前等了 %v, want 3 个 23 次", n, *sent, *waited)
	}
	if len(*slept) != 22 || slices.Max(*slept) != 256*time.Second {
		t.Errorf("每次之前都按节奏等: %v", *slept)
	}
}

// 没人在等的那一路没查成,不挡同一位歌手接着被播到时的查询;它自己照样退避。
func TestMBIdleFailureDoesNotBlockPlayback(t *testing.T) {
	const who = "Idle Backoff Artist"
	clearBackoff := func() {
		for _, k := range []string{who, who + "\x00idle"} {
			mbPrimaryNameMu.Lock()
			delete(mbLookupFailedUntil, k)
			delete(mbPrimaryNameCache, k)
			mbPrimaryNameMu.Unlock()
			artistAliasMu.Lock()
			delete(artistAliasFailedUntil, k)
			delete(artistAliasCache, k)
			artistAliasMu.Unlock()
		}
	}
	clearBackoff()
	t.Cleanup(clearBackoff)
	calls := withFakeMBFetch(t, func(string) ([]byte, error) { return nil, mbBusyErr() })
	for _, c := range []struct {
		name string
		ctx  context.Context
		want int
	}{
		{"后台", withBackgroundOutbound(context.Background()), 2},
		{"后台再来", withBackgroundOutbound(context.Background()), 0},
		{"播到这位", context.Background(), 2},
		{"播放那一路没查成的,后台也不去", withBackgroundOutbound(context.Background()), 0},
	} {
		before := len(*calls)
		musicBrainzArtistAliases(c.ctx, who)
		canonicalArtistViaMusicBrainz(c.ctx, who)
		if got := len(*calls) - before; got != c.want {
			t.Errorf("%s: 问了 %d 次, want %d", c.name, got, c.want)
		}
	}
}

// 存量别名重核里被限流挡下的放回队尾再问,不让整批白做。
func TestRecheckArtistAliasesRequeuesHeldBack(t *testing.T) {
	answer := fakeMBArtists(map[string][2]string{"Jay Chou": {"周杰伦", "Jay Chou"}}, nil)
	busy := 3
	withFakeMBFetch(t, func(url string) ([]byte, error) {
		if busy > 0 {
			busy--
			return nil, mbBusyErr()
		}
		return answer(url)
	})
	withArtistAliasCache(t, map[string]string{"Jay Chou": "周杰伦"})
	withEnrichCache(t, enrichMap{})
	if changed, complete := recheckArtistAliases(context.Background(), migrationScope{all: true}); changed != 0 || !complete {
		t.Errorf("changed=%d complete=%v, want 0 true", changed, complete)
	}
}

// 各路归到哪一边:用户点的整批、同专辑预取算有人在等;整批补录音和别名重核能一直等,跟听歌报告同一个 goroutine 的身份补核不等。
func TestMBPaceMarks(t *testing.T) {
	for file, want := range map[string]string{
		"lyricsfillsweep.go":    "if req.manual {\n\t\tctx = withMBAttended(ctx)\n\t}\n\tstatus = runLyricsFillSweepKeys(ctx,",
		"albumprefetch.go":      "resolveEnrichAsync(withBackgroundOutbound(withMBAttended(",
		"songentitymb.go":       "ctx = withMBPatient(ctx)\n\tsettled := fetchMBRecordings(withBackgroundOutbound(ctx),",
		"artistaliasrecheck.go": "recheckArtistAliases(withMBPatient(withBackgroundOutbound(ctx)), scope)",
		"identityrecheck.go":    "recheckArtistIdentities(withBackgroundOutbound(env.ctx),",
	} {
		if !containsCode(readSource(t, file), want) {
			t.Errorf("%s 里没有 %s", file, strings.ReplaceAll(want, "\n", " "))
		}
	}
}
