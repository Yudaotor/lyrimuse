package main

import (
	"bytes"
	"encoding/json"
	"log/slog"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"
)

// 流式写必须跟原来的 json.Marshal(map) 逐字节一致:key 排序、HTML 转义、Unknown 原样写回都要对上。
func TestWriteEnrichSnapshotMatchesMarshal(t *testing.T) {
	snap := map[string]enrichEntry{
		"周杰伦|晴天|叶惠美":           {Lyrics: bt("[00:01.00]故事的小黄花\n"), CoverURL: "https://example.com/a.jpg?x=1&y=2"},
		"AC/DC|Back In Black|": {LyricsYRC: bt(`[0,1000](0,500,0)Back (500,500,0)<in>`)},
		`Tom "T" & Jerry|<b>|`: {Lyrics: bt("a\u2028b")},
		"":                     {},
		"ゆず|夏色|":               {Unknown: map[string]json.RawMessage{"future_field": json.RawMessage(`{"n":1}`)}},
	}
	want, err := json.Marshal(snap)
	if err != nil {
		t.Fatal(err)
	}
	var got bytes.Buffer
	if err := writeEnrichSnapshot(&got, snap); err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(got.Bytes(), want) {
		t.Fatalf("stream output differs from json.Marshal\n got: %s\nwant: %s", got.Bytes(), want)
	}

	var empty bytes.Buffer
	if err := writeEnrichSnapshot(&empty, map[string]enrichEntry{}); err != nil {
		t.Fatal(err)
	}
	if empty.String() != "{}" {
		t.Fatalf("empty snapshot = %q, want {}", empty.String())
	}
}

// 节流:先写;间隔内再来的请求合成一次补写;flush 取消排着的补写并当场写;正在播的这首当场写单条快照,整份跟别的改动一起攒着。
func TestRequestEnrichSaveThrottle(t *testing.T) {
	var saves atomic.Int32
	origNow, origInterval := enrichSaveNow, enrichSaveMinInterval
	enrichSaveThrottleMu.Lock()
	origThrottled, origLast := enrichSaveThrottled, enrichLastSaveAt
	enrichSaveThrottleMu.Unlock()
	origPlaying := enrichPlayingKey.Load()
	t.Cleanup(func() {
		enrichSaveThrottleMu.Lock()
		if enrichSaveTimer != nil {
			enrichSaveTimer.Stop()
			enrichSaveTimer = nil
		}
		cancelEnrichDeferredSaveLocked()
		enrichSaveThrottled, enrichLastSaveAt = origThrottled, origLast
		enrichSaveThrottleMu.Unlock()
		enrichSaveNow, enrichSaveMinInterval = origNow, origInterval
		enrichPlayingKey.Store(origPlaying)
	})
	enrichSaveNow = func() { saves.Add(1) }
	enrichSaveMinInterval = 80 * time.Millisecond

	// 节流关着(CLI / 测试的默认):每次都当场写。
	enrichSaveThrottleMu.Lock()
	enrichSaveThrottled = false
	enrichSaveThrottleMu.Unlock()
	requestEnrichSave()
	requestEnrichSave()
	if n := saves.Load(); n != 2 {
		t.Fatalf("throttle off: saves = %d, want 2", n)
	}

	saves.Store(0)
	enrichSaveThrottleMu.Lock()
	enrichSaveThrottled = true
	enrichLastSaveAt = time.Time{}
	enrichSaveThrottleMu.Unlock()

	requestEnrichSave() // 距上次很久:当场写
	if n := saves.Load(); n != 1 {
		t.Fatalf("leading save: saves = %d, want 1", n)
	}
	for i := 0; i < 5; i++ { // 间隔内连来五次:只排一次补写
		requestEnrichSave()
	}
	if n := saves.Load(); n != 1 {
		t.Fatalf("within interval: saves = %d, want still 1", n)
	}
	deadline := time.Now().Add(2 * time.Second)
	for saves.Load() < 2 && time.Now().Before(deadline) {
		time.Sleep(5 * time.Millisecond)
	}
	if n := saves.Load(); n != 2 {
		t.Fatalf("trailing save: saves = %d, want 2", n)
	}
	time.Sleep(150 * time.Millisecond)
	if n := saves.Load(); n != 2 {
		t.Fatalf("no extra saves after trailing: saves = %d, want 2", n)
	}

	// flush:间隔内先排上补写,flush 当场写并取消它。
	requestEnrichSave()
	requestEnrichSave()
	flushEnrichSave()
	if n := saves.Load(); n != 3 && n != 4 {
		t.Fatalf("flush: saves = %d, want 3 or 4", n)
	}
	before := saves.Load()
	time.Sleep(150 * time.Millisecond)
	if n := saves.Load(); n != before {
		t.Fatalf("flush must cancel the pending trailing save: %d → %d", before, n)
	}

	// 正在播的这首:单条快照当场写(App 读它出词),整份落盘跟预取的别的歌一起攒着,到点只写一次。
	savedPath, savedCache, savedDelay := enrichPath, enrichCache, enrichBackgroundSaveDelay
	t.Cleanup(func() { enrichPath, enrichCache, enrichBackgroundSaveDelay = savedPath, savedCache, savedDelay })
	enrichBackgroundSaveDelay = 40 * time.Millisecond
	enrichPath = filepath.Join(t.TempDir(), "lyrimuse-enrich-cache.json")
	enrichMu.Lock()
	enrichCache = map[string]enrichEntry{"a|now|b": {Lyrics: bt("[00:01.00]hi")}}
	enrichMu.Unlock()
	noteEnrichPlayingKey("a|now|b")
	requestEnrichSave() // 刚写过:接下来都在间隔内
	before = saves.Load()
	commitEnrichSave("x|prefetch|y")
	commitEnrichSave("a|now|b")
	commitEnrichSave("a|now|b")
	if n := saves.Load(); n != before {
		t.Fatalf("playing key must not save the whole cache at once: %d → %d", before, n)
	}
	if _, err := os.Stat(playingEntryPath()); err != nil {
		t.Fatalf("playing entry must be written at once: %v", err)
	}
	deadline = time.Now().Add(2 * time.Second)
	for saves.Load() == before && time.Now().Before(deadline) {
		time.Sleep(5 * time.Millisecond)
	}
	time.Sleep(150 * time.Millisecond)
	if n := saves.Load(); n != before+1 {
		t.Fatalf("the commits must coalesce into one deferred save: %d → %d", before, n)
	}
}

// saveTempDirs 给清保存残骸的测试备好数据目录和缓存目录,交回写文件的函数(stale = 修改时间放到 25 小时前)。
func saveTempDirs(t *testing.T) (data, cache string, write func(path string, stale bool) string) {
	t.Helper()
	data, cache = t.TempDir(), t.TempDir()
	t.Setenv("LYRIMUSE_CACHE_DIR", cache)
	savedPath, savedLock := enrichPath, singleInstanceLockFile
	singleInstanceLockFile = nil
	t.Cleanup(func() {
		if singleInstanceLockFile != nil {
			singleInstanceLockFile.Close()
		}
		enrichPath, singleInstanceLockFile = savedPath, savedLock
	})
	enrichPath = filepath.Join(data, "lyrimuse-enrich-cache.json")
	past := time.Now().Add(-25 * time.Hour)
	return data, cache, func(path string, stale bool) string {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte("{}"), 0o600); err != nil {
			t.Fatal(err)
		}
		if stale {
			if err := os.Chtimes(path, past, past); err != nil {
				t.Fatal(err)
			}
		}
		return path
	}
}

func expectSaveTemps(t *testing.T, gone, kept []string) {
	t.Helper()
	for _, p := range gone {
		if _, err := os.Lstat(p); !os.IsNotExist(err) {
			t.Errorf("%s 该清掉: %v", filepath.Base(p), err)
		}
	}
	for _, p := range kept {
		if _, err := os.Lstat(p); err != nil {
			t.Errorf("%s 不该动: %v", filepath.Base(p), err)
		}
	}
}

// 保存残骸:数据目录、缓存目录里超过一天的删,刚写的留(可能是别的进程正在写),名字不是引擎 / App 起的临时文件、不在这一层的
// 一概不碰。
func TestRemoveStaleSaveTemps(t *testing.T) {
	data, cache, write := saveTempDirs(t)
	const uuid = "0F8FAD5B-D9CB-469F-A165-70867728950E"
	gone := []string{
		write(enrichPath+".tmp.111", true),
		write(filepath.Join(data, "lyrimuse-lyrics-fill-status.json.tmp.3181325520"), true),
		write(filepath.Join(data, "lyrimuse-outbound-cooldowns.json.tmp32806466"), true),
		write(filepath.Join(cache, "lyrimuse-mb-recordings.json.tmp.3140602392"), true),
		write(filepath.Join(data, "lyrimuse-enrich-index.json.tmp.link-4534-1798444159000000000"), true),
		write(filepath.Join(data, "lyrimuse-listens.jsonl.tmp"), true),
		write(filepath.Join(data, "lyrimuse-now-playing-artwork.sb-fc3afe98-2lfvOZ"), true),
		write(filepath.Join(data, ".config.json."+uuid+".tmp"), true),
		write(filepath.Join(data, ".lyrimuse-features.json."+uuid+".tmp"), true),
	}
	link := filepath.Join(data, "lyrimuse-link.json.tmp.5")
	if err := os.Symlink(write(filepath.Join(data, "target.json"), true), link); err != nil {
		t.Fatal(err)
	}
	dirNamedTemp := filepath.Join(data, "lyrimuse-dir.json.tmp.6")
	write(filepath.Join(dirNamedTemp, "a.json"), true)
	kept := []string{
		write(enrichPath, true),
		write(enrichPath+".tmp.222", false),
		write(enrichPath+".bak-before-y", true),
		write(enrichPath+".tmp.bak", true),
		write(filepath.Join(data, "backup-before-x.json"), true),
		write(filepath.Join(data, "notes.tmp.123"), true),
		write(filepath.Join(data, "lyrics", "lyrimuse-a.tmp.1"), true),
		write(enrichPath+".keynorm-20261228-042052.bak", true),
		write(enrichPath+".tmp.12a", true),
		write(filepath.Join(data, "lyrimuse-listens.jsonl"), true),
		write(filepath.Join(data, "lyrimuse-now-playing-artwork.sb-fc3afe98-2lfvOY"), false),
		write(filepath.Join(data, "photo.sb-fc3afe98-2lfvOZ"), true),
		write(filepath.Join(data, ".config.json."+uuid+".bak"), true),
		write(filepath.Join(data, ".notes."+uuid+".tmp"), true),
		link, dirNamedTemp, filepath.Join(data, "target.json"),
	}
	removeStaleSaveTemps()
	expectSaveTemps(t, gone, kept)
}

// 主缓存和索引的临时文件:持着 collector.lock、自己又没在保存时,刚留下的也清;别的文件照旧要放够一天。
func TestRemoveStaleSaveTempsFreshEnrichTemps(t *testing.T) {
	data, cache, write := saveTempDirs(t)
	fresh := func() []string {
		return []string{
			write(enrichPath+".tmp.704992008", false),
			write(filepath.Join(data, "lyrimuse-enrich-index.json.tmp.42"), false),
			write(filepath.Join(data, "lyrimuse-enrich-index.json.tmp.link-4534-1798444159000000000"), false),
		}
	}
	others := []string{
		write(enrichPath, false),
		write(filepath.Join(data, "lyrimuse-enrich-index.json"), false),
		write(enrichPath+".tmp.bak", false),
		write(filepath.Join(data, "lyrimuse-enrich-restore.json.tmp.1"), false),
		write(filepath.Join(data, "lyrimuse-listens.jsonl.tmp"), false),
		write(filepath.Join(cache, "lyrimuse-enrich-cache.json.tmp.7"), false),
	}
	temps := fresh()

	removeStaleSaveTemps()
	expectSaveTemps(t, nil, append(temps, others...)) // 没拿到锁:可能有别的进程在写

	if !ensureExclusiveForMaintenance(data) {
		t.Fatal("拿不到 collector.lock")
	}
	enrichSaveMu.Lock()
	removeStaleSaveTemps()
	enrichSaveMu.Unlock()
	expectSaveTemps(t, nil, append(temps, others...)) // 本进程正在保存

	lock := filepath.Join(data, "collector.lock")
	if err := os.Rename(lock, lock+".moved"); err != nil {
		t.Fatal(err)
	}
	write(lock, false)
	removeStaleSaveTemps()
	expectSaveTemps(t, nil, append(temps, others...)) // 锁文件被换掉,手里那把不作数
	if err := os.Rename(lock+".moved", lock); err != nil {
		t.Fatal(err)
	}

	removeStaleSaveTemps()
	expectSaveTemps(t, temps, others)
	if !enrichSaveMu.TryLock() {
		t.Fatal("清完没放开 enrichSaveMu")
	}
	enrichSaveMu.Unlock()
}

// 数据目录读不了:照常返回,缓存目录照清。
func TestRemoveStaleSaveTempsUnreadableDir(t *testing.T) {
	data, cache, write := saveTempDirs(t)
	kept := write(enrichPath+".tmp.1", true)
	gone := write(filepath.Join(cache, "lyrimuse-mb-recordings.json.tmp.2"), true)
	if err := os.Chmod(data, 0); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Chmod(data, 0o700) })
	removeStaleSaveTemps()
	if err := os.Chmod(data, 0o700); err != nil {
		t.Fatal(err)
	}
	expectSaveTemps(t, []string{gone}, []string{kept})
}

// restoreEnrichSaveStateOnCleanup 存下节流相关的全局状态,测试结束时停掉排着的定时器、原样还原。
func restoreEnrichSaveStateOnCleanup(t *testing.T) {
	origNow, origInterval := enrichSaveNow, enrichSaveMinInterval
	origBackground, origBookkeeping := enrichBackgroundSaveDelay, enrichBookkeepingSaveDelay
	enrichSaveThrottleMu.Lock()
	origThrottled, origLast := enrichSaveThrottled, enrichLastSaveAt
	enrichSaveThrottleMu.Unlock()
	origPlaying := enrichPlayingKey.Load()
	t.Cleanup(func() {
		enrichSaveThrottleMu.Lock()
		if enrichSaveTimer != nil {
			enrichSaveTimer.Stop()
			enrichSaveTimer = nil
		}
		cancelEnrichDeferredSaveLocked()
		enrichSaveThrottled, enrichLastSaveAt = origThrottled, origLast
		enrichSaveThrottleMu.Unlock()
		enrichSaveNow, enrichSaveMinInterval = origNow, origInterval
		enrichBackgroundSaveDelay, enrichBookkeepingSaveDelay = origBackground, origBookkeeping
		enrichPlayingKey.Store(origPlaying)
	})
}

func waitEnrichSaves(t *testing.T, saves *atomic.Int32, want int32, within time.Duration) {
	t.Helper()
	deadline := time.Now().Add(within)
	for saves.Load() < want && time.Now().Before(deadline) {
		time.Sleep(5 * time.Millisecond)
	}
	if n := saves.Load(); n != want {
		t.Fatalf("saves = %d, want %d", n, want)
	}
}

// 改动攒着、到点只写一次,正在播的这首也一样;两种延后先到期的为准,后来的不往后推;flush 取消排着的。
func TestRequestEnrichSaveForDefersOtherSongs(t *testing.T) {
	var saves atomic.Int32
	restoreEnrichSaveStateOnCleanup(t)
	enrichSaveNow = func() { saves.Add(1) }
	enrichSaveMinInterval = 5 * time.Millisecond
	enrichBackgroundSaveDelay = 40 * time.Millisecond
	enrichBookkeepingSaveDelay = 160 * time.Millisecond
	enrichSaveThrottleMu.Lock()
	enrichSaveThrottled, enrichLastSaveAt = true, time.Time{}
	enrichSaveThrottleMu.Unlock()
	noteEnrichPlayingKey("p|now|x")

	for range 5 {
		requestEnrichSaveFor("o|other|y")
	}
	commitEnrichSave("o|other|z")
	if n := saves.Load(); n != 0 {
		t.Fatalf("别的歌的改动不该当场写: saves = %d", n)
	}
	waitEnrichSaves(t, &saves, 1, 2*time.Second)
	time.Sleep(100 * time.Millisecond)
	if n := saves.Load(); n != 1 {
		t.Fatalf("攒着的那几次到点只该写一次: saves = %d", n)
	}

	saves.Store(0)
	requestEnrichSaveFor("p|now|x")
	if n := saves.Load(); n != 0 {
		t.Fatalf("正在播的这首也攒着,不该当场整份写: saves = %d", n)
	}
	waitEnrichSaves(t, &saves, 1, 2*time.Second)

	// 记账那次(160ms)排着,再来一条别的歌(40ms):提前到 40ms,原来那次不再写。
	saves.Store(0)
	time.Sleep(10 * time.Millisecond)
	requestEnrichBookkeepingSave("o|other|y")
	requestEnrichSaveFor("o|other|y")
	waitEnrichSaves(t, &saves, 1, 2*time.Second)
	time.Sleep(200 * time.Millisecond)
	if n := saves.Load(); n != 1 {
		t.Fatalf("提前之后原来那次不该再写: saves = %d", n)
	}

	// 别的歌那次(40ms)排着,再来记账(160ms):不往后推,40ms 写一次,160ms 不再写。
	saves.Store(0)
	time.Sleep(10 * time.Millisecond)
	requestEnrichSaveFor("o|other|y")
	requestEnrichBookkeepingSave("o|other|y")
	waitEnrichSaves(t, &saves, 1, 2*time.Second)
	time.Sleep(200 * time.Millisecond)
	if n := saves.Load(); n != 1 {
		t.Fatalf("更晚的请求不该往后推、也不该另写一次: saves = %d", n)
	}

	saves.Store(0)
	requestEnrichSaveFor("o|other|y")
	flushEnrichSave()
	time.Sleep(100 * time.Millisecond)
	if n := saves.Load(); n != 1 {
		t.Fatalf("flush 应当当场写一次并取消排着的: saves = %d", n)
	}
}

// 整份写盘期间正在播的那首又改过:写完补写一次单条快照,它要比主缓存新;期间没改过就不补写。
func TestSaveKeepsPlayingEntryFresh(t *testing.T) {
	restoreEnrichSaveStateOnCleanup(t)
	savedPath, savedCache := enrichPath, enrichCache
	t.Cleanup(func() {
		enrichMu.Lock()
		enrichPath, enrichCache = savedPath, savedCache
		enrichMu.Unlock()
	})
	const key = "p|now|x"
	enrichMu.Lock()
	enrichPath = filepath.Join(t.TempDir(), "lyrimuse-enrich-cache.json")
	enrichCache = map[string]enrichEntry{key: {Lyrics: bt("[00:01.00]v1")}}
	enrichMu.Unlock()
	noteEnrichPlayingKey(key)
	writeCache := func() {
		if err := os.WriteFile(enrichPath, []byte("{}"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	// 假的整份写盘:取完快照、改名之前,正在播的那首又提交了一次(单条快照照常当场写)
	saveKeepingPlayingEntryFresh(func() {
		enrichMu.Lock()
		enrichCache[key] = enrichEntry{Lyrics: bt("[00:01.00]v2")}
		enrichMu.Unlock()
		notePlayingEntryChanged(key)
		writeCache()
	})
	snap, err := os.Stat(playingEntryPath())
	if err != nil {
		t.Fatal(err)
	}
	cache, err := os.Stat(enrichPath)
	if err != nil {
		t.Fatal(err)
	}
	if !snap.ModTime().After(cache.ModTime()) {
		t.Fatalf("写盘期间改过,写完单条快照应当比主缓存新: snapshot %v cache %v", snap.ModTime(), cache.ModTime())
	}
	saveKeepingPlayingEntryFresh(writeCache)
	again, err := os.Stat(playingEntryPath())
	if err != nil {
		t.Fatal(err)
	}
	if !again.ModTime().Equal(snap.ModTime()) {
		t.Fatal("写盘期间没改过,不该补写单条快照")
	}
}

// 换歌那一拍:新这首已经有条目就当场写单条快照,没有条目的歌不写快照;排着的整份落盘不提前,预取那首的改动在小文件里。
func TestNotePlayingKeyWritesSnapshotWithoutPromotingSave(t *testing.T) {
	var saves atomic.Int32
	restoreEnrichSaveStateOnCleanup(t)
	savedPath, savedCache := enrichPath, enrichCache
	t.Cleanup(func() { enrichPath, enrichCache = savedPath, savedCache })
	enrichPath = filepath.Join(t.TempDir(), "lyrimuse-enrich-cache.json")
	enrichMu.Lock()
	enrichCache = map[string]enrichEntry{"n|next|y": {Lyrics: bt("[00:01.00]next")}}
	enrichMu.Unlock()
	enrichSaveNow = func() { saves.Add(1) }
	enrichSaveMinInterval = 5 * time.Millisecond
	enrichBackgroundSaveDelay = time.Hour
	restoreEnrichPendingOnCleanup(t)
	enrichPendingWriteDelay = 5 * time.Millisecond
	enrichSaveThrottleMu.Lock()
	enrichSaveThrottled, enrichLastSaveAt = true, time.Time{}
	enrichSaveThrottleMu.Unlock()

	noteEnrichPlayingKey("p|now|x")
	if _, err := os.Stat(playingEntryPath()); err == nil {
		t.Fatal("内存里没有条目的歌不该写单条快照")
	}
	requestEnrichSaveFor("n|next|y")
	if n := saves.Load(); n != 0 {
		t.Fatalf("预取的那首还不是正在播的,不该当场写: saves = %d", n)
	}
	noteEnrichPlayingKey("n|next|y")
	b, err := os.ReadFile(playingEntryPath())
	if err != nil {
		t.Fatalf("换到已有条目的歌,应当当场写单条快照: %v", err)
	}
	var got playingEntryFile
	if err := json.Unmarshal(b, &got); err != nil || got.Key != "n|next|y" || !got.Entry.Lyrics.EqualString("[00:01.00]next") {
		t.Fatalf("单条快照内容不对: %+v err=%v", got, err)
	}
	pending := readEnrichPendingFile(t, 2*time.Second)
	if !pending.Entries["n|next|y"].Lyrics.EqualString("[00:01.00]next") {
		t.Fatalf("预取那首的改动该在小文件里: %+v", pending.Entries)
	}
	if n := saves.Load(); n != 0 {
		t.Fatalf("换歌不该把整份落盘提前: saves = %d", n)
	}
	enrichSaveThrottleMu.Lock()
	deferred := enrichDeferredSaveTimer != nil
	enrichSaveThrottleMu.Unlock()
	if !deferred {
		t.Fatal("整份落盘应当照旧排着")
	}
}

// 整份落盘那行日志的 by 是真正要存的那个函数:跳过落盘包装函数和 enrichSaveNow 那个包级匿名函数。
func TestLogEnrichSaveNamesCaller(t *testing.T) {
	restoreEnrichSaveStateOnCleanup(t)
	savedPath, savedCache, savedLogger := enrichPath, enrichCache, slog.Default()
	t.Cleanup(func() {
		enrichPath, enrichCache = savedPath, savedCache
		slog.SetDefault(savedLogger)
	})
	enrichPath = filepath.Join(t.TempDir(), "lyrimuse-enrich-cache.json")
	var buf bytes.Buffer
	slog.SetDefault(slog.New(slog.NewTextHandler(&buf, nil)))
	for _, c := range []struct {
		save func()
		want string
	}{
		{saveFromFakeMigration, "by=saveFromFakeMigration"},
		{saveViaEnrichSaveNow, "by=saveViaEnrichSaveNow"},
	} {
		buf.Reset()
		enrichMu.Lock()
		enrichCache = map[string]enrichEntry{"a|b|c": {TS: 1}}
		enrichDirty = true
		enrichMu.Unlock()
		c.save()
		if !bytes.Contains(buf.Bytes(), []byte(`msg="cache: saved"`)) || !bytes.Contains(buf.Bytes(), []byte(c.want)) {
			t.Errorf("want %s in:\n%s", c.want, buf.String())
		}
	}
}

func saveFromFakeMigration() { saveEnrichCache() }

func saveViaEnrichSaveNow() {
	enrichSaveNow = func() { saveKeepingPlayingEntryFresh(saveEnrichCache) }
	enrichSaveNow()
}
