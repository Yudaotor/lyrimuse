package main

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// 节拍周期设成一小时、真定时器不会走到,由用例自己 tickLocked 推进拍号。
func manualBeat() *wakeBeat { return &wakeBeat{period: time.Hour} }

func (b *wakeBeat) tickForTest() {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.tickLocked(time.Now())
}

func drained(ch chan time.Time) bool {
	select {
	case <-ch:
		return true
	default:
		return false
	}
}

func TestWakeBeatAlignsSamePeriodSubscribers(t *testing.T) {
	b := manualBeat()
	a, late, fast := make(chan time.Time, 1), make(chan time.Time, 1), make(chan time.Time, 1)
	defer b.join(2*time.Hour, a)()
	b.tickForTest() // 第 1 拍
	defer b.join(2*time.Hour, late)()
	defer b.join(time.Hour, fast)()
	type want struct{ a, late, fast bool }
	steps := []want{
		{a: true, late: false, fast: true}, // 第 2 拍:a 数满两拍;late 订阅后才过一拍,不投
		{a: false, late: false, fast: true},
		{a: true, late: true, fast: true}, // 第 4 拍:两个两小时的订阅同一拍到
		{a: false, late: false, fast: true},
		{a: true, late: true, fast: true},
	}
	for i, w := range steps {
		b.tickForTest()
		got := want{drained(a), drained(late), drained(fast)}
		if got != w {
			t.Fatalf("第 %d 拍:投递 %+v,想要 %+v", i+2, got, w)
		}
	}
}

func TestWakeBeatFirstDeliveryWaitsOnePeriod(t *testing.T) {
	b := manualBeat()
	ch := make(chan time.Time, 1)
	defer b.join(3*time.Hour, ch)()
	for i := 1; i <= 2; i++ {
		b.tickForTest()
		if drained(ch) {
			t.Fatalf("订阅后第 %d 拍就投了,没先等满一个周期", i)
		}
	}
	b.tickForTest()
	if !drained(ch) {
		t.Fatal("订阅后第 3 拍没投")
	}
}

func TestWakeBeatDropsWhenSubscriberBehind(t *testing.T) {
	b := manualBeat()
	ch := make(chan time.Time, 1)
	defer b.join(time.Hour, ch)()
	b.tickForTest()
	b.tickForTest() // 通道已满:这一拍丢掉,不阻塞
	if !drained(ch) || drained(ch) {
		t.Fatal("通道满时应只留一拍")
	}
}

func TestWakeBeatStopsWithLastSubscriber(t *testing.T) {
	b := manualBeat()
	release1 := b.join(time.Hour, make(chan time.Time, 1))
	release2 := b.join(time.Hour, make(chan time.Time, 1))
	if on, n := b.running(); !on || n != 2 {
		t.Fatalf("两个订阅时 running=%v subs=%d", on, n)
	}
	release1()
	release1()
	if on, n := b.running(); !on || n != 1 {
		t.Fatalf("退一个(重复退)后 running=%v subs=%d", on, n)
	}
	release2()
	if on, n := b.running(); on || n != 0 {
		t.Fatalf("全退后 running=%v subs=%d,节拍没停表", on, n)
	}
	defer b.join(time.Hour, make(chan time.Time, 1))()
	if on, _ := b.running(); !on {
		t.Fatal("停表后再订阅没有重新计时")
	}
}

func TestWakeBeatFiresOnRealTimer(t *testing.T) {
	b := &wakeBeat{period: 10 * time.Millisecond}
	k := b.cadence(20 * time.Millisecond)
	defer k.Stop()
	if !k.beating() {
		t.Fatal("周期是节拍整数倍,应挂在节拍上")
	}
	for i := 0; i < 2; i++ {
		select {
		case <-k.C:
		case <-time.After(2 * time.Second):
			t.Fatalf("第 %d 次没等到节拍", i+1)
		}
	}
}

func TestCadenceFallsBackToOwnTimer(t *testing.T) {
	b := manualBeat()
	if b.fits(0) {
		t.Fatal("周期 0 不该挂节拍")
	}
	k := b.cadence(10 * time.Millisecond)
	defer k.Stop()
	if k.beating() {
		t.Fatal("周期短于节拍,不该挂节拍")
	}
	if on, _ := b.running(); on {
		t.Fatal("没人挂节拍,节拍却在计时")
	}
	select {
	case <-k.C:
	case <-time.After(2 * time.Second):
		t.Fatal("自己计时的 cadence 没有到点")
	}
	k.retime(90 * time.Minute) // 不是一小时的整数倍
	if k.beating() {
		t.Fatal("周期不是节拍整数倍,不该挂节拍")
	}
	k.retime(2 * time.Hour)
	if on, n := b.running(); !k.beating() || !on || n != 1 {
		t.Fatalf("retime 到节拍整数倍后 beating=%v running=%v subs=%d", k.beating(), on, n)
	}
	before := k.C
	k.retime(10 * time.Millisecond)
	if on, n := b.running(); k.beating() || on || n != 0 {
		t.Fatalf("retime 回短周期后没退出节拍:running=%v subs=%d", on, n)
	}
	if k.C != before {
		t.Fatal("retime 换掉了 C")
	}
	select {
	case <-k.C:
	case <-time.After(2 * time.Second):
		t.Fatal("retime 回短周期后没有到点")
	}
	k.Stop()
	if k.beating() {
		t.Fatal("Stop 之后仍算挂在节拍上")
	}
}

// 盯得了目录时请求循环的兜底挂共用节拍(几个循环同一拍醒),盯不了时按各自的 poll 计时。
func TestRequestWakeupsFallbackOnSharedBeat(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	dir := t.TempDir()
	_, watched := requestWakeups(ctx, dir, 500*time.Millisecond)
	defer watched.Stop()
	if watched.beat != sharedWakeBeat || !watched.beating() {
		t.Fatal("盯得了目录时兜底没有挂共用节拍")
	}
	_, polled := requestWakeups(ctx, filepath.Join(dir, "missing"), 500*time.Millisecond)
	defer polled.Stop()
	if polled.beating() {
		t.Fatal("盯不了目录时应按 poll 自己计时")
	}
	sub := filepath.Join(dir, "sub")
	if err := os.Mkdir(sub, 0o700); err != nil {
		t.Fatal(err)
	}
	_, moved := requestWakeups(ctx, sub, 10*time.Millisecond)
	defer moved.Stop()
	if err := os.Remove(sub); err != nil {
		t.Fatal(err)
	}
	select {
	case <-moved.C:
		if moved.beating() {
			t.Fatal("目录没了之后仍挂在节拍上")
		}
	case <-time.After(5 * time.Second):
		t.Fatal("目录没了之后没有退回按 poll 计时")
	}
}

// 常驻循环的周期兜底都走 newCadence:换回 time.NewTicker 就各自错开相位,空闲时多出一倍的进程叫醒。
func TestResidentLoopsUseSharedBeat(t *testing.T) {
	for file, snippet := range map[string]string{
		"poller.go":           "ticker := newCadence(pollInterval)",
		"companionlaunch.go":  "ticker := newCadence(interval)",
		"dirwatch.go":         "ticker := newCadence(requestWatchFallback)",
		"logsink.go":          "t := newCadence(30 * time.Second)",
		"lbretry.go":          "t := newCadence(lbRetryInterval)",
		"lfmretry.go":         "t := newCadence(lfmRetryInterval)",
		"songentitystore.go":  "check := newCadence(songShareCheckInterval)",
		"prefetchimport.go":   "ticker := newCadence(prefetchImportCheckInterval)",
		"lyricsourcestats.go": "t := newCadence(lyricSourceStatsFlushEvery)",
		"neteasepodcast.go":   "ticker := newCadence(recheck)",
	} {
		src, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		if !containsCode(string(src), snippet) {
			t.Errorf("%s 里找不到 %q", file, snippet)
		}
	}
	for _, d := range []time.Duration{pollInterval, companionIdleInterval, requestWatchFallback, 30 * time.Second,
		lbRetryInterval, lfmRetryInterval, songShareCheckInterval, prefetchImportCheckInterval, lyricSourceStatsFlushEvery,
		neteaseEpisodesPathCheckInterval} {
		if !sharedWakeBeat.fits(d) {
			t.Errorf("%v 不是共用节拍 %v 的整数倍,会落回各自计时", d, sharedWakeBeat.period)
		}
	}
}
