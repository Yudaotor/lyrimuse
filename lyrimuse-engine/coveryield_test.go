package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"log"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// 取设备封面那一路(trackEnrichment 分派链的第一个分支)做完第一趟要把开播那一次调用让给后面的分支。见 09 章决策 486。

const (
	yieldTestArtist, yieldTestAlbum = rescoreTestArtist, "Fixtures"
	yieldTestBundle                 = "com.example.player"
)

// yieldTestEnv:假 deezer(只开这一个源,数被问了几次)、沉降那几档调成没有、机翻关掉、抓日志。
type yieldTestEnv struct {
	fetches atomic.Int32
	// noLyrics:假 deezer 这一轮答「没有」。
	noLyrics atomic.Bool
	logs     *lockedBuffer
}

type lockedBuffer struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (b *lockedBuffer) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.Write(p)
}

func (b *lockedBuffer) count(sub string) int {
	b.mu.Lock()
	defer b.mu.Unlock()
	return strings.Count(b.buf.String(), sub)
}

func setupYieldTest(t *testing.T) *yieldTestEnv {
	t.Helper()
	env := &yieldTestEnv{logs: &lockedBuffer{}}
	setupRescoreTest(t, []string{"deezer"}, nil)
	deezerResolve = func(ctx context.Context, artist, title, album string, durationSecs float64, isrc string) deezerResult {
		env.fetches.Add(1)
		if env.noLyrics.Load() {
			return deezerResult{}
		}
		return deezerResult{lyrics: rescoreTestNewBody, title: title, artist: artist, durationSecs: 180}
	}
	featuresRef().LyricsMachineTranslation = false
	savedDelays, savedTried := deviceCoverSettleDelays, deviceCoverUpgradeTried
	deviceCoverSettleDelays, deviceCoverUpgradeTried = nil, map[string]bool{}
	prevOut := log.Writer()
	log.SetOutput(env.logs)
	t.Cleanup(func() {
		log.SetOutput(prevOut)
		enrichMu.Lock()
		deviceCoverSettleDelays, deviceCoverUpgradeTried = savedDelays, savedTried
		enrichMu.Unlock()
	})
	return env
}

// coverFetches:取设备封面那一路跑完了几次。沉降那几档调成没有之后,每跑一次、条目还不是设备封面,就记一行这个。
func (env *yieldTestEnv) coverFetches(key string) int {
	return env.logs.count("no usable artwork from " + yieldTestBundle + ` for "` + key + `"`)
}

// yieldSeed:缓存里只放这一条,记成正在播的。
func yieldSeed(t *testing.T, title string, e enrichEntry) string {
	t.Helper()
	key := enrichKey(yieldTestArtist, title, yieldTestAlbum)
	enrichMu.Lock()
	enrichCache = enrichMapOf(map[string]enrichEntry{key: e})
	enrichInflight = map[string]bool{}
	enrichMu.Unlock()
	noteEnrichPlayingKey(key)
	return key
}

// emptyDue:没歌词、补空到期,外围补全的次数已经用完(那一档不起)。
func emptyDue() enrichEntry {
	return enrichEntry{TS: time.Now().Add(-72 * time.Hour).Unix(), PeripheralRetryCount: peripheralBackfillMaxAttempts}
}

func yieldInflight(key string) bool {
	enrichMu.Lock()
	defer enrichMu.Unlock()
	return enrichInflight[key]
}

// holdDeviceCoverFetch 捏住读 App 封面文件要过的那把锁:取设备封面那一路起了就停在第一步、占位不放,返回的函数放行。
func holdDeviceCoverFetch(t *testing.T) (release func()) {
	t.Helper()
	appPlaybackArtworkMu.Lock()
	var once sync.Once
	release = func() { once.Do(appPlaybackArtworkMu.Unlock) }
	t.Cleanup(release)
	return release
}

func waitLyricsFilled(t *testing.T, key string) enrichEntry {
	t.Helper()
	waitFor(t, "补空那一轮写回歌词", func() bool {
		e, _ := cacheEntry(t, key)
		return !e.Lyrics.IsZero() && !yieldInflight(key)
	})
	e, _ := cacheEntry(t, key)
	return e
}

// 播放器给不出封面、条目没歌词:开播那一次调用起的是取设备封面,它占着的时候别的分支不起;它做完第一趟就起补空,
// 这一次播放里取设备封面只跑一次。
func TestDeviceCoverFetchYieldsTheDispatchToTheNextBranch(t *testing.T) {
	env := setupYieldTest(t)
	const title = "No Artwork"
	key := yieldSeed(t, title, emptyDue())
	release := holdDeviceCoverFetch(t)

	trackEnrichment(yieldTestArtist, title, yieldTestAlbum, yieldTestBundle, 180, true, false)
	if !yieldInflight(key) {
		t.Fatal("开播那一次该起取设备封面那一路")
	}
	trackEnrichment(yieldTestArtist, title, yieldTestAlbum, yieldTestBundle, 180, false, false)
	if n := env.fetches.Load(); n != 0 {
		t.Fatalf("取设备封面占着的时候别的分支不起,歌词源却被问了 %d 次", n)
	}

	release()
	e := waitLyricsFilled(t, key)
	if !e.Lyrics.EqualString(rescoreTestNewBody) || e.LyricsSource != "deezer" || e.LyricsFillTS == 0 {
		t.Errorf("取完封面该起补空:source=%q fill_ts=%d", e.LyricsSource, e.LyricsFillTS)
	}
	if e.LyricsDecision == nil || e.LyricsDecision.Path != lyricsDecisionPathRefill || e.LyricsDecision.DurationSecs != 180 {
		t.Errorf("这一轮该记成补空、按开播时报的曲长搜:%+v", e.LyricsDecision)
	}
	if n := env.fetches.Load(); n != 1 {
		t.Errorf("补空只起一轮,歌词源被问了 %d 次", n)
	}
	waitFor(t, "取设备封面那一路收工", func() bool { return env.coverFetches(key) >= 1 })
	if n := env.coverFetches(key); n != 1 {
		t.Errorf("同一次播放里取设备封面只跑一次,跑了 %d 次", n)
	}
	if e.CoverSource != "" || e.CoverURL != "" {
		t.Errorf("没取到封面,封面字段不该动:%q %q", e.CoverSource, e.CoverURL)
	}
}

// 让出的那一遍不算新曲目开播:什么都不欠的条目一个分支都不起(回不到取设备封面);各分支自己的上限、退避照旧
// —— 补空刚失败过一次的不再补,下一次开播照旧只取一次封面。
func TestDispatchAgainNeverReentersDeviceCoverFetchAndKeepsBranchLimits(t *testing.T) {
	env := setupYieldTest(t)
	release := holdDeviceCoverFetch(t)
	again := func(title string) {
		dispatchAgainFor(yieldTestArtist, title, yieldTestAlbum, yieldTestBundle, 180, false)()
	}

	settled := emptyDue()
	settled.Lyrics, settled.LyricsSource = bt(rescoreTestNewBody), "deezer"
	settled.LyricsScoringVersion, settled.LyricsScoringRevision = lyricsScoringVersion, lyricsScoringRevision
	settled.LyricsYRC = bt("[5000,1000](5000,500,0)Brand (5500,500,0)new")
	key := yieldSeed(t, "Nothing Due", settled)
	again("Nothing Due")
	if yieldInflight(key) {
		t.Fatal("什么都不欠的条目,让出的那一遍不该起任何分支(取设备封面只在开播那一次起)")
	}

	// 小设备封面换清晰版那一档同样要「新曲目开播」,让出的那一遍不起、每次启动一次的记号不动。
	savedDir := deviceArtworkDir
	t.Cleanup(func() { deviceArtworkDir = savedDir })
	deviceArtworkDir = t.TempDir()
	small, ok := saveDeviceArtwork(makeTestJPEG(t, 120, 120), "image/jpeg")
	if !ok || !deviceCoverSmall(small) {
		t.Fatalf("准备小设备封面: %q ok=%v", small, ok)
	}
	smallCover := settled
	smallCover.CoverURL, smallCover.CoverSource = small, "device"
	key = yieldSeed(t, "Small Cover", smallCover)
	again("Small Cover")
	enrichMu.Lock()
	tried := deviceCoverUpgradeTried[key]
	enrichMu.Unlock()
	if tried || yieldInflight(key) {
		t.Errorf("让出的那一遍不该起小设备封面换清晰版:tried=%v inflight=%v", tried, yieldInflight(key))
	}

	// 补空答「没有」:记下这次补空的时刻、进退避。
	env.noLyrics.Store(true)
	key = yieldSeed(t, "Still Empty", emptyDue())
	again("Still Empty")
	if !yieldInflight(key) {
		t.Fatal("没歌词、补空到期的条目,让出的那一遍该起补空")
	}
	waitFor(t, "补空那一轮收工", func() bool {
		e, _ := cacheEntry(t, key)
		return e.LyricsFillTS > 0 && !yieldInflight(key)
	})
	if n := env.fetches.Load(); n != 1 {
		t.Fatalf("补空该问一次,问了 %d 次", n)
	}
	again("Still Empty")
	if yieldInflight(key) || env.fetches.Load() != 1 {
		t.Errorf("补空还在退避里,让出的那一遍不该再补:inflight=%v 问了 %d 次", yieldInflight(key), env.fetches.Load())
	}
	// 下一次开播:封面还是没有,照旧起取设备封面(每次开播一次)。
	trackEnrichment(yieldTestArtist, "Still Empty", yieldTestAlbum, yieldTestBundle, 180, true, false)
	if !yieldInflight(key) || env.fetches.Load() != 1 {
		t.Errorf("下一次开播该起取设备封面、不问歌词源:inflight=%v 问了 %d 次", yieldInflight(key), env.fetches.Load())
	}
	// 收尾:切到别的歌再放行,这一路收工时不再让出,不留后台任务到用例外面。
	noteEnrichPlayingKey(enrichKey(yieldTestArtist, "Elsewhere", yieldTestAlbum))
	release()
	waitFor(t, "取设备封面那一路收工", func() bool { return !yieldInflight(key) })
}

// 封面已经是设备直送 / 播放器自带的条目:开播那一次调用直接起后面的分支,不取设备封面,跟让出无关。
func TestSettledDeviceCoverEntriesDispatchAsBefore(t *testing.T) {
	for _, source := range []string{"device", "player"} {
		t.Run(source, func(t *testing.T) {
			env := setupYieldTest(t)
			e := emptyDue()
			e.CoverURL, e.CoverSource = "https://covers.example.invalid/"+source+".jpg", source
			e.MotionCoverChecked, e.MotionCoverFor, e.MotionCoverSources = true, e.CoverURL, motionCoverSourcesKey(features())
			const title = "Has Cover"
			key := yieldSeed(t, title, e)
			holdDeviceCoverFetch(t)
			trackEnrichment(yieldTestArtist, title, yieldTestAlbum, yieldTestBundle, 180, true, false)
			got := waitLyricsFilled(t, key)
			if got.LyricsSource != "deezer" || env.fetches.Load() != 1 {
				t.Errorf("开播那一次该直接补空:source=%q 问了 %d 次", got.LyricsSource, env.fetches.Load())
			}
			if got.CoverURL != e.CoverURL || got.CoverSource != source {
				t.Errorf("封面不该动:%q %q", got.CoverSource, got.CoverURL)
			}
			if n := env.coverFetches(key); n != 0 {
				t.Errorf("不该取设备封面,跑了 %d 次", n)
			}
		})
	}
}

// applyDeviceCoverUpgrade 什么时候让出:条目还在、正在播的还是这一首才让;让的时候占位已经放开,读到的是这一趟写完封面的条目。
func TestApplyDeviceCoverUpgradeYieldsOnlyForThePlayingEntry(t *testing.T) {
	setupYieldTest(t)
	const bundle, artist, title, album = "com.apple.Music", "Singer", "Song", "Album"
	key := enrichKey(artist, title, album)
	other := enrichKey(artist, "Another Song", album)
	run := func(t *testing.T, seed enrichMap, playing string) (yields int, atYield enrichEntry, heldAtYield bool) {
		t.Helper()
		enrichMu.Lock()
		enrichCache = seed
		enrichInflight = map[string]bool{key: true}
		enrichMu.Unlock()
		noteEnrichPlayingKey(playing)
		applyDeviceCoverUpgrade(context.Background(), key, artist, title, album, bundle, func() {
			yields++
			enrichMu.Lock()
			atYield, heldAtYield = enrichCache.at(key), enrichInflight[key]
			enrichMu.Unlock()
		})
		if yieldInflight(key) {
			t.Error("这一路收工时要放开占位")
		}
		return yields, atYield, heldAtYield
	}

	t.Run("还在播这一首", func(t *testing.T) {
		yields, _, held := run(t, enrichMapOf(map[string]enrichEntry{key: emptyDue()}), key)
		if yields != 1 || held {
			t.Errorf("该让出一次、让出时占位已放开:yields=%d held=%v", yields, held)
		}
	})
	t.Run("已经切歌", func(t *testing.T) {
		if yields, _, _ := run(t, enrichMapOf(map[string]enrichEntry{key: emptyDue(), other: emptyDue()}), other); yields != 0 {
			t.Errorf("切到别的歌之后不该再过分派链:yields=%d", yields)
		}
	})
	t.Run("条目被删了", func(t *testing.T) {
		if yields, _, _ := run(t, newEnrichMap(0), key); yields != 0 {
			t.Errorf("条目不在了不该再过分派链(会当成新歌重新解析):yields=%d", yields)
		}
	})
	t.Run("取到封面", func(t *testing.T) {
		savedDir := deviceArtworkDir
		t.Cleanup(func() { deviceArtworkDir = savedDir })
		deviceArtworkDir = t.TempDir()
		dir := t.TempDir()
		statePath, artPath := filepath.Join(dir, "state.json"), filepath.Join(dir, "artwork")
		setAppPlaybackArtworkSource(newAppStateReader(statePath), artPath)
		t.Cleanup(func() { setAppPlaybackArtworkSource(nil, "") })
		art := makeTestJPEG(t, 640, 640)
		if err := os.WriteFile(artPath, art, 0o644); err != nil {
			t.Fatal(err)
		}
		sum := sha256.Sum256(art)
		rec := appSourceRec(os.Getpid(), 4, 1, title, time.Now())
		rec.Artwork = &appStateArtwork{SHA256: hex.EncodeToString(sum[:]), Mime: "image/jpeg", Bytes: len(art), PlaySeq: 4}
		writeAppStateFile(t, statePath, rec)

		yields, atYield, held := run(t, enrichMapOf(map[string]enrichEntry{key: emptyDue()}), key)
		if yields != 1 || held {
			t.Fatalf("该让出一次、让出时占位已放开:yields=%d held=%v", yields, held)
		}
		if atYield.CoverSource != "device" || !strings.HasPrefix(atYield.CoverURL, deviceArtworkURLPrefix) {
			t.Errorf("让出时读到的该是写完设备封面的条目:%q %q", atYield.CoverSource, atYield.CoverURL)
		}
	})
}

// 接线:取设备封面那个分支把让出函数交给 applyDeviceCoverUpgrade,歌名给播放器原样报的那份(trackEnrichment 自己会再归一);
// 让出排在放开占位之后。
func TestDeviceCoverYieldIsWired(t *testing.T) {
	src := string(mustRead(t, "enrich.go"))
	for _, n := range []string{
		"go applyDeviceCoverUpgrade(withPlayerCover(withOnDemandLyricRound(context.Background()), playerCover), key, artist, title, album, bundleID,\n\t\t\t\tdispatchAgainFor(artist, reported.Title, album, bundleID, durationSecs, radio))",
		"deviceCoverUpgradePass(ctx, key, artist, title, album, bundleID)\n\tenrichMu.Lock()\n\tdelete(enrichInflight, key)\n\texists := enrichCache.has(key)\n\tenrichMu.Unlock()",
		"if exists && isEnrichPlayingKey(key) {\n\t\tyield()\n\t}",
	} {
		if !containsCode(src, n) {
			t.Errorf("enrich.go 缺 %q", n)
		}
	}
	if a, b := strings.Index(src, "delete(enrichInflight, key)\n\texists := enrichCache.has(key)"), strings.Index(src, "if exists && isEnrichPlayingKey(key) {"); a < 0 || b < a {
		t.Error("让出要排在放开占位之后")
	}
}
