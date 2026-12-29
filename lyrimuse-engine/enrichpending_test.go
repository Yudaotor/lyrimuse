package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func restoreEnrichPendingOnCleanup(t *testing.T) {
	t.Helper()
	savedDelay, savedNow := enrichPendingWriteDelay, enrichPendingNow
	enrichMu.Lock()
	savedKeys, savedSeq, savedNew := enrichPendingKeys, enrichPendingSeq, enrichPendingHasNew
	enrichPendingKeys, enrichPendingHasNew = map[string]uint64{}, false
	enrichMu.Unlock()
	t.Cleanup(func() {
		enrichPendingTimerMu.Lock()
		if enrichPendingTimer != nil {
			enrichPendingTimer.Stop()
			enrichPendingTimer = nil
		}
		enrichPendingTimerMu.Unlock()
		enrichPendingWriteDelay, enrichPendingNow = savedDelay, savedNow
		enrichMu.Lock()
		enrichPendingKeys, enrichPendingSeq, enrichPendingHasNew = savedKeys, savedSeq, savedNew
		enrichMu.Unlock()
	})
}

// readEnrichPendingFile 等小文件出现并读出来。
func readEnrichPendingFile(t *testing.T, within time.Duration) enrichPendingFile {
	t.Helper()
	deadline := time.Now().Add(within)
	for {
		b, err := os.ReadFile(enrichPendingPath())
		if err == nil {
			var f enrichPendingFile
			if err := json.Unmarshal(b, &f); err != nil {
				t.Fatalf("小文件解不开: %v", err)
			}
			return f
		}
		if time.Now().After(deadline) {
			t.Fatalf("等不到小文件: %v", err)
		}
		time.Sleep(5 * time.Millisecond)
	}
}

func withEnrichPendingCache(t *testing.T, cache enrichMap) {
	t.Helper()
	savedPath, savedCache, savedDirty := enrichPath, enrichCache, enrichDirty
	t.Cleanup(func() {
		enrichMu.Lock()
		enrichPath, enrichCache, enrichDirty = savedPath, savedCache, savedDirty
		enrichMu.Unlock()
	})
	enrichMu.Lock()
	enrichPath = filepath.Join(t.TempDir(), "lyrimuse-enrich-cache.json")
	enrichCache = cache
	enrichMu.Unlock()
	restoreEnrichPendingOnCleanup(t)
	enrichPendingWriteDelay = time.Millisecond
}

// 带 key 的改动攒一下写进小文件;整份落盘之后清掉已经写进去的,取快照之后又改的留着重写;一条不剩就删文件。
func TestEnrichPendingWriteAndClearAfterFullSave(t *testing.T) {
	withEnrichPendingCache(t, enrichMapOf(map[string]enrichEntry{"a|1|x": {Lyrics: bt("A")}, "b|2|y": {Lyrics: bt("B")}}))
	noteEnrichPending("a|1|x", false)
	noteEnrichPending("b|2|y", false)
	f := readEnrichPendingFile(t, time.Second)
	if f.Entries.size() != 2 || !f.Entries.at("a|1|x").Lyrics.EqualString("A") {
		t.Fatalf("两条都该在小文件里: %+v", f.Entries)
	}
	enrichMu.Lock()
	seq := enrichPendingSeqLocked()
	enrichMu.Unlock()
	noteEnrichPending("b|2|y", false) // 取快照之后又改了一次
	enrichPendingSavedThrough(seq)
	f = readEnrichPendingFile(t, time.Second)
	if f.Entries.has("a|1|x") || f.Entries.size() != 1 {
		t.Fatalf("整份落盘之后只该剩取快照之后改的那条: %+v", f.Entries)
	}
	enrichMu.Lock()
	seq = enrichPendingSeqLocked()
	enrichMu.Unlock()
	enrichPendingSavedThrough(seq)
	if _, err := os.Stat(enrichPendingPath()); !os.IsNotExist(err) {
		t.Fatalf("一条不剩时该删掉小文件: %v", err)
	}
}

// 新歌进缓存:写完小文件就提醒歌曲实体增量重算,不等整份落盘;只是改了旧条目不提醒。
func TestEnrichPendingNewKeyNudgesSongEntities(t *testing.T) {
	withEnrichPendingCache(t, enrichMapOf(map[string]enrichEntry{"a|1|x": {Lyrics: bt("A")}}))
	select {
	case <-songEntityCacheSaved:
	default:
	}
	noteEnrichPending("a|1|x", false)
	readEnrichPendingFile(t, time.Second)
	select {
	case <-songEntityCacheSaved:
		t.Fatal("只是改了旧条目,不该提醒增量重算")
	case <-time.After(20 * time.Millisecond):
	}
	noteEnrichPending("a|1|x", true)
	select {
	case <-songEntityCacheSaved:
	case <-time.After(time.Second):
		t.Fatal("新歌进缓存该提醒增量重算")
	}
}

// 启动时小文件比主缓存新:叠回内存、记成待落盘;比主缓存旧就不动。
func TestApplyEnrichPendingAtLoad(t *testing.T) {
	withEnrichPendingCache(t, enrichMapOf(map[string]enrichEntry{"a|1|x": {Lyrics: bt("old")}}))
	cachePath := enrichPath
	if err := os.WriteFile(cachePath, []byte(`{}`), 0o644); err != nil {
		t.Fatal(err)
	}
	b, _ := json.Marshal(enrichPendingFile{Entries: enrichMapOf(map[string]enrichEntry{"a|1|x": {Lyrics: bt("new")}, "c|3|z": {Lyrics: bt("C")}})})
	if err := os.WriteFile(enrichPendingPath(), b, 0o644); err != nil {
		t.Fatal(err)
	}
	old := time.Now().Add(-time.Minute)
	if err := os.Chtimes(enrichPendingPath(), old, old); err != nil {
		t.Fatal(err)
	}
	applyEnrichPendingAtLoad(cachePath)
	enrichMu.Lock()
	got := enrichCache.at("a|1|x").Lyrics
	enrichMu.Unlock()
	if !got.EqualString("old") {
		t.Fatalf("小文件比主缓存旧,不该叠回: %q", got)
	}
	newer := time.Now().Add(time.Minute)
	if err := os.Chtimes(enrichPendingPath(), newer, newer); err != nil {
		t.Fatal(err)
	}
	applyEnrichPendingAtLoad(cachePath)
	enrichMu.Lock()
	got, c, dirty, pending := enrichCache.at("a|1|x").Lyrics, enrichCache.at("c|3|z").Lyrics, enrichDirty, len(enrichPendingKeys)
	enrichMu.Unlock()
	if !got.EqualString("new") || !c.EqualString("C") || !dirty || pending != 2 {
		t.Fatalf("小文件比主缓存新,该叠回并记成待落盘: a=%q c=%q dirty=%v pending=%d", got, c, dirty, pending)
	}
}

// 小文件里的条目拆掉了候选明细:明细先写进旁路文件。引擎没等到整份落盘就没了,启动时叠回的是拆过的那一份,
// 「解析决策」照样能按指纹从旁路文件里把候选找回来。内存里的条目不动,还带着明细。
func TestEnrichPendingWritesDecisionSidecar(t *testing.T) {
	d := fullDecision("first", 1700000000, "netease")
	withEnrichPendingCache(t, enrichMapOf(map[string]enrichEntry{"a|1|x": {Lyrics: bt("A"), LyricsDecision: d, LyricsDecisionApplied: d}}))
	noteEnrichPending("a|1|x", false)
	f := readEnrichPendingFile(t, time.Second)
	got := f.Entries.at("a|1|x").LyricsDecision
	if got == nil || hasDecisionDetails(got) || !got.DetailsExternal {
		t.Fatalf("小文件里应是拆过明细的判决: %+v", got)
	}
	back := withDecisionDetails("a|1|x", got)
	if !hasDecisionDetails(back) || len(back.Candidates) != 2 || back.Candidates[0].Source != "netease" {
		t.Fatalf("应能从旁路文件找回候选明细: %+v", back)
	}
	enrichMu.Lock()
	mem := enrichCache.at("a|1|x").LyricsDecision
	enrichMu.Unlock()
	if !hasDecisionDetails(mem) {
		t.Error("内存里的条目不该被拆")
	}
}

// 主缓存还没有(新装后头一次整份落盘之前就退出了):启动时待落盘小文件照样叠回内存。
func TestLoadEnrichCacheWithoutMainFileAppliesPending(t *testing.T) {
	withEnrichPendingCache(t, newEnrichMap(0))
	cachePath := enrichPath
	b, _ := json.Marshal(enrichPendingFile{Entries: enrichMapOf(map[string]enrichEntry{"a|1|x": {Lyrics: bt("A")}})})
	if err := os.WriteFile(enrichPendingPath(), b, 0o644); err != nil {
		t.Fatal(err)
	}
	loadEnrichCache(cachePath)
	enrichMu.Lock()
	got, dirty, pending := enrichCache.at("a|1|x").Lyrics, enrichDirty, len(enrichPendingKeys)
	enrichMu.Unlock()
	if !got.EqualString("A") || !dirty || pending != 1 {
		t.Fatalf("主缓存不在时小文件该叠回: a=%q dirty=%v pending=%d", got, dirty, pending)
	}
}
