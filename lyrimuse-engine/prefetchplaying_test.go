package main

import (
	"context"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// prefetchPlayingFiles 在临时目录建两个本机文件(内容不要紧)和第一个的同名 .lrc(每 2 秒一句,14 句),返回两个路径。
func prefetchPlayingFiles(t *testing.T) (withLRC, other string) {
	t.Helper()
	dir := t.TempDir()
	withLRC, other = filepath.Join(dir, "待播 测试.flac"), filepath.Join(dir, "正在放.flac")
	var lrc strings.Builder
	for k := 1; k <= 14; k++ {
		lrc.WriteString("[00:" + strconv.Itoa((2*k)/10) + strconv.Itoa((2*k)%10) + ".00]待播 第" + strconv.Itoa(k) + "句\n")
	}
	for p, body := range map[string]string{withLRC: "x", other: "x", filepath.Join(dir, "待播 测试.lrc"): lrc.String()} {
		if err := os.WriteFile(p, []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	t.Cleanup(func() { noteLocalFileCurrentTrack("", "", "", ""); setNativeLyricSourcesForPlayer("") })
	enrichMu.Lock()
	enrichCache, enrichInflight = map[string]enrichEntry{}, map[string]bool{}
	enrichMu.Unlock()
	return withLRC, other
}

// 中继推「上次播放」卡片、上送上一首的收听也调 trackEnrichment,那首是别的播放器放的:不能拿它设同源(正在放的播放器),
// 不然正在放本机文件的这首和它的待播预取读不到文件旁的歌词(02 章决策 330)。
func TestTrackEnrichmentForAnotherTrackKeepsPlayingPlayer(t *testing.T) {
	env := setupYieldTest(t)
	env.noLyrics.Store(true)
	audio, other := prefetchPlayingFiles(t)
	noteEnrichPlayingKey(playingEnrichKey("某人", "正在放", ""))
	trackEnrichment("某人", "正在放", "", anyListenBundleID, 30, true, false)
	noteLocalFileCurrentTrack(anyListenBundleID, "某人", "正在放", other)
	if playingPlayer() != playerAnyListen {
		t.Fatalf("开播那一拍按正在放的播放器设: %q", playingPlayer())
	}
	trackEnrichment("别人", "上次播放的歌", "专辑", appleMusicBundleID, 200, false, false)
	if playingPlayer() != playerAnyListen || !isNativeLyricSource(localFileLyricsSource) {
		t.Fatalf("别的歌不改正在放的播放器: player=%q localfile native=%v", playingPlayer(), isNativeLyricSource(localFileLyricsSource))
	}
	key := enrichKey("某人", "待播 测试", "")
	queueUpcomingEnrich([]upcomingTrack{{artist: "某人", title: "待播 测试", duration: 30, path: audio}}, 0)
	waitPrefetchResolved(key)
	if e, ok := cacheEntry(t, key); !ok || e.LyricsSource != localFileLyricsSource {
		t.Errorf("待播预取读到文件旁的 .lrc: ok=%v source=%q", ok, e.LyricsSource)
	}
	trackEnrichment("某人", "正在放", "", anyListenBundleID, 30, false, false)
	if playingPlayer() != playerAnyListen {
		t.Errorf("正在播的这首照常设: %q", playingPlayer())
	}
	noteEnrichPlayingKey(playingEnrichKey("别人", "上次播放的歌", "专辑"))
	trackEnrichment("别人", "上次播放的歌", "专辑", appleMusicBundleID, 200, false, false)
	if playingPlayer() != playerAppleMusic {
		t.Errorf("换成它在播之后按它设: %q", playingPlayer())
	}
}

// 待播预取那一轮还在等联网源时这首开播了:文件旁的歌词照先上屏的规矩上屏,不等这一轮的联网源回齐(02 章决策 330)。
func TestPrefetchRoundShowsEarlyOnceItsTrackStartsPlaying(t *testing.T) {
	setupYieldTest(t)
	release, asleep := make(chan struct{}), make(chan bool, 4)
	var answered atomic.Bool
	deezerResolve = func(ctx context.Context, artist, title, album string, durationSecs float64, isrc string) deezerResult {
		select {
		case <-release:
		case <-ctx.Done():
		}
		answered.Store(true)
		return deezerResult{}
	}
	savedGrace, savedTap := earlyLyricsGrace, earlyLyricsWatchTap
	earlyLyricsGrace = 10 * time.Millisecond
	earlyLyricsWatchTap = func(w *earlyLyricsWatch) {
		select {
		case asleep <- w != nil && w.asleep:
		default:
		}
	}
	audio, other := prefetchPlayingFiles(t)
	key := enrichKey("某人", "待播 测试", "")
	t.Cleanup(func() {
		close(release)
		waitPrefetchResolved(key)
		earlyLyricsGrace, earlyLyricsWatchTap = savedGrace, savedTap
	})
	setNativeLyricSourcesForPlayer(anyListenBundleID)
	noteLocalFileCurrentTrack(anyListenBundleID, "某人", "正在放", other)
	noteEnrichPlayingKey(enrichKey("某人", "正在放", ""))
	queueUpcomingEnrich([]upcomingTrack{{artist: "某人", title: "待播 测试", duration: 30, path: audio}}, 0)
	select {
	case a := <-asleep:
		if !a {
			t.Fatal("没在播时首轮的先上屏观察器睡着")
		}
	case <-time.After(5 * time.Second):
		t.Fatal("预取那一轮没起")
	}
	if _, ok := cacheEntry(t, key); ok {
		t.Fatal("没在播时首轮不先上屏")
	}
	noteEnrichPlayingKey(key)
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if e, ok := cacheEntry(t, key); ok {
			if answered.Load() {
				t.Fatal("联网源回话之后才上屏,不是先上屏")
			}
			if e.LyricsSource != localFileLyricsSource || !e.PeripheralPending {
				t.Fatalf("先上屏的是文件旁那份: source=%q pending=%v", e.LyricsSource, e.PeripheralPending)
			}
			return
		}
		time.Sleep(5 * time.Millisecond)
	}
	t.Fatal("开播后预取那一轮的首轮没先上屏")
}

// 先上屏的观察器:目标那首没在播时不打分,开播(noteEnrichPlayingKey)那一拍醒来。
func TestEarlyLyricsWatchSleepsUntilTargetPlays(t *testing.T) {
	saved := enrichPlayingKey.Load()
	t.Cleanup(func() { enrichPlayingKey.Store(saved) })
	noteEnrichPlayingKey("别的|歌|")
	ctx := withEarlyLyricsTarget(withProvisionalLyrics(context.Background(), func(neteaseInfo, []scoredLyricCandidateResult) {}), "目标|歌|")
	w := newEarlyLyricsWatch(ctx, "目标", "歌", 30)
	if w == nil || w.active() || w.wakeC() == nil {
		t.Fatalf("没在播时睡着、等开播: w=%v", w != nil)
	}
	noteEnrichPlayingKey("又一首|歌|")
	select {
	case <-w.wakeC():
	default:
		t.Fatal("换了正在播的就叫醒")
	}
	if w.wake() || w.active() {
		t.Fatal("换成的不是目标,接着睡")
	}
	noteEnrichPlayingKey("目标|歌|")
	select {
	case <-w.wakeC():
	default:
		t.Fatal("目标开播叫醒")
	}
	if !w.wake() || !w.active() || w.wakeC() != nil {
		t.Fatal("目标开播后醒着")
	}
	if newEarlyLyricsWatch(withProvisionalLyrics(context.Background(), func(neteaseInfo, []scoredLyricCandidateResult) {}), "目标", "歌", 30) != nil {
		t.Error("没挂目标的(升级、补空、手动搜索)不先上屏")
	}
}

// 同专辑预取那一轮不用播放器自己的信号:它那首开播、观察器醒来时问一次播放器说没说没有人声,说了就不先上屏(这一轮认不了
// 纯音乐标记,先上屏的词多半又要撤);没说照常先上屏。只问一次。见 02 章决策 333。
func TestEarlyLyricsWatchWithoutPlayerSignalHoldsWhenPlayerSaysNoVocals(t *testing.T) {
	saved := enrichPlayingKey.Load()
	t.Cleanup(func() { enrichPlayingKey.Store(saved) })
	noteEnrichPlayingKey("别的|歌|")
	ctx := withEarlyLyricsTarget(withProvisionalLyrics(context.Background(), func(neteaseInfo, []scoredLyricCandidateResult) {}), "目标|歌|")
	for _, says := range []bool{true, false} {
		w := newEarlyLyricsWatch(ctx, "目标", "歌", 30)
		asked := 0
		w.noVocalsHint = func() bool { asked++; return says }
		if w.wake() || asked != 0 {
			t.Fatalf("没在播时不问: asked=%d", asked)
		}
		noteEnrichPlayingKey("目标|歌|")
		woke := w.wake()
		w.wake()
		if woke == says || w.active() == says || asked != 1 {
			t.Errorf("播放器说没有人声=%v: 醒来=%v 还在等先上屏=%v 问了 %d 次", says, woke, w.active(), asked)
		}
		noteEnrichPlayingKey("别的|歌|")
	}
	if !containsCode(readSource(t, "enrich.go"), `} else if earlyWatch != nil {
		earlyWatch.noVocalsHint = func() bool { return playerNoVocalsHintBeforeSearch(reg, providerQuery) }`) {
		t.Error("不用播放器信号的那一轮挂上醒来时问的纯音乐提示")
	}
}
