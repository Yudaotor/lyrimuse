package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// 条目又有了正文(删之前别处刚写进来)就不删,也不忘记录。
func TestRemoveEmptiedBodyKeepsFileWhenEntryHasBody(t *testing.T) {
	withTempLeanCache(t)
	resetBodyHealStateForTest(t)
	const key = "Lyrimuse测试|O Mighty Sea|测试专辑"
	entry := enrichEntry{Lyrics: bt("[00:01.00]o mighty sea"), LyricsSource: lyricSourceKuwo}
	putEntriesForTest(enrichMapOf(map[string]enrichEntry{key: entry}))
	saveEnrichCache()
	removeEmptiedLyricsBody(key)
	if _, err := os.Stat(bodySidePath(enrichBodiesDir(), key)); err != nil {
		t.Fatalf("有正文的条目不删小文件: %v", err)
	}
	enrichSaveMu.Lock()
	crc := enrichBodyCRCs[key]
	enrichSaveMu.Unlock()
	if crc == 0 {
		t.Fatal("有正文的条目不忘记录")
	}
}

// 删之前拷的快照(正文已经退回到这份小文件)照样读得回:删之前先钉回内存。
func TestRemoveEmptiedBodyPinsEvictedBodies(t *testing.T) {
	withTempLeanCache(t)
	withBodyEviction(t)
	resetBodyHealStateForTest(t)
	const key = "Lyrimuse测试|Outlaw|测试专辑"
	entry := enrichEntry{Lyrics: bt("[00:01.00]outlaw line"), LyricsSource: lyricSourceKuwo}
	putEntriesForTest(enrichMapOf(map[string]enrichEntry{key: entry}))
	saveEnrichCache()
	enrichMu.Lock()
	snap := enrichCache.at(key)
	enrichMu.Unlock()
	if snap.Lyrics.resident() {
		t.Fatal("前提:存盘之后应该退回")
	}
	emptied := snap
	resetRemovedSourceLyrics(&emptied)
	putEntriesForTest(enrichMapOf(map[string]enrichEntry{key: emptied}))
	saveEnrichCache()
	removeEmptiedLyricsBody(key)
	clearBodyFileCacheForTest()
	if _, err := os.Stat(bodySidePath(enrichBodiesDir(), key)); !os.IsNotExist(err) {
		t.Fatal("前提:小文件删掉了")
	}
	if snap.Lyrics.String() != "[00:01.00]outlaw line" {
		t.Fatal("删之前要钉住,快照读得回")
	}
}

// 条目删掉、启动清孤儿文件之后,同一个 key 又带着同一份正文回来:正文小文件要重新写出来。
func TestSweptOrphanBodyRewrittenWhenKeyComesBack(t *testing.T) {
	withTempLeanCache(t)
	resetBodyHealStateForTest(t)
	const key = "Lyrimuse测试|Olavi|测试专辑"
	entry := enrichEntry{Lyrics: bt("[00:01.00]olavi"), LyricsSource: lyricSourceKuwo}
	putEntriesForTest(enrichMapOf(map[string]enrichEntry{key: entry}))
	saveEnrichCache()
	enrichMu.Lock()
	enrichCache.del(key)
	enrichMu.Unlock()
	sweepKeyedDir(enrichBodiesDir(), "lyrics bodies")
	side := bodySidePath(enrichBodiesDir(), key)
	if _, err := os.Stat(side); !os.IsNotExist(err) {
		t.Fatal("前提:孤儿文件清掉了")
	}
	putEntriesForTest(enrichMapOf(map[string]enrichEntry{key: entry}))
	saveEnrichCache()
	if parseEnrichBody(mustRead(t, side)) == nil {
		t.Fatal("key 回来时正文小文件要重新写出来")
	}
}

// 启动导入:正文小文件缺了、拿没动过的导出文件补回来的不让迁移补扫;同时文件被用户改过的照常补扫。
func TestStartupImportDoesNotRecheckRestoredBodies(t *testing.T) {
	dir := withLyricsFileStateEnv(t)
	saveEnrichLoadFlags(t)
	enrichSaveMu.Lock()
	savedCRCs, savedCRCDir := enrichBodyCRCs, enrichBodyCRCsDir
	enrichSaveMu.Unlock()
	t.Cleanup(func() {
		enrichSaveMu.Lock()
		enrichBodyCRCs, enrichBodyCRCsDir = savedCRCs, savedCRCDir
		enrichSaveMu.Unlock()
	})
	const restoredKey, editedKey = "Lyrimuse测试|补回|测试专辑", "Lyrimuse测试|手改|测试专辑"
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		restoredKey: {Lyrics: bt("[00:01.00]补回这一句"), LyricsSource: lyricSourceKuwo},
		editedKey:   {Lyrics: bt("[00:01.00]原来这一句"), LyricsSource: lyricSourceKuwo},
	}))
	exportLyricsFiles()
	resetLyricsFileStateForTest()

	editedPath := filepath.Join(dir, sanitizeLyricsFilename(editedKey)+".lrc")
	orig := string(mustRead(t, editedPath))
	if err := os.WriteFile(editedPath, []byte(strings.Replace(orig, "原来这一句", "改过这一句", 1)), 0o644); err != nil {
		t.Fatal(err)
	}
	future := time.Now().Add(time.Minute)
	_ = os.Chtimes(editedPath, future, future)

	enrichMu.Lock()
	for _, k := range []string{restoredKey, editedKey} {
		e := enrichCache.at(k)
		e.Lyrics = bodyText{}
		enrichCache.set(k, e)
	}
	lyricsImportRestoreKeys = map[string]bool{restoredKey: true, editedKey: true}
	enrichMu.Unlock()

	keys := importLyricsFromFilesForRecheck()
	enrichMu.Lock()
	restored, edited := enrichCache.at(restoredKey).Lyrics, enrichCache.at(editedKey).Lyrics
	enrichMu.Unlock()
	if !restored.EqualString("[00:01.00]补回这一句") || !edited.EqualString("[00:01.00]改过这一句") {
		t.Fatalf("两条都要从文件补回: %q / %q", restored, edited)
	}
	if len(keys) != 1 || keys[0] != editedKey {
		t.Fatalf("只有文件被改过的那条补扫,得到 %q", keys)
	}
}

// 运行中导出的文件下次启动前没有落盘的状态记录:补回的正文跟主缓存记的校验值相同就认是引擎自己那一份、不补扫;
// 文件被改过、算出来对不上的照常补扫。
func TestStartupImportSkipsRestoresMatchingCacheCRCWithoutFileState(t *testing.T) {
	dir := withLyricsFileStateEnv(t)
	saveEnrichLoadFlags(t)
	savedRestoreCRCs := lyricsImportRestoreCRCs
	enrichSaveMu.Lock()
	savedCRCs, savedCRCDir := enrichBodyCRCs, enrichBodyCRCsDir
	enrichSaveMu.Unlock()
	t.Cleanup(func() {
		lyricsImportRestoreCRCs = savedRestoreCRCs
		enrichSaveMu.Lock()
		enrichBodyCRCs, enrichBodyCRCsDir = savedCRCs, savedCRCDir
		enrichSaveMu.Unlock()
	})
	const restoredKey, editedKey = "Lyrimuse测试|运行中导出|测试专辑", "Lyrimuse测试|运行中导出又手改|测试专辑"
	orig := enrichMapOf(map[string]enrichEntry{
		restoredKey: {Lyrics: bt("[00:01.00]运行中导出的这一句"), LyricsTr: bt("[00:01.00]译文这一句"), LyricsSource: lyricSourceKuwo},
		editedKey:   {Lyrics: bt("[00:01.00]原来这一句"), LyricsSource: lyricSourceKuwo},
	})
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{restoredKey: orig.at(restoredKey), editedKey: orig.at(editedKey)}))
	exportLyricsFiles()
	resetLyricsFileStateForTest()
	if err := os.Remove(lyricsFileStatePath()); err != nil {
		t.Fatal(err)
	}

	editedPath := filepath.Join(dir, sanitizeLyricsFilename(editedKey)+".lrc")
	text := string(mustRead(t, editedPath))
	if err := os.WriteFile(editedPath, []byte(strings.Replace(text, "原来这一句", "改过这一句", 1)), 0o644); err != nil {
		t.Fatal(err)
	}

	enrichMu.Lock()
	for _, k := range []string{restoredKey, editedKey} {
		e := enrichCache.at(k)
		e.Lyrics, e.LyricsTr = bodyText{}, bodyText{}
		enrichCache.set(k, e)
	}
	lyricsImportRestoreKeys = map[string]bool{restoredKey: true, editedKey: true}
	lyricsImportRestoreCRCs = map[string]uint32{restoredKey: enrichBodyCRC(orig.at(restoredKey)), editedKey: enrichBodyCRC(orig.at(editedKey))}
	enrichMu.Unlock()

	keys := importLyricsFromFilesForRecheck()
	enrichMu.Lock()
	restored, edited := enrichCache.at(restoredKey), enrichCache.at(editedKey).Lyrics
	enrichMu.Unlock()
	if !restored.Lyrics.Equal(orig.at(restoredKey).Lyrics) || !restored.LyricsTr.Equal(orig.at(restoredKey).LyricsTr) ||
		!edited.EqualString("[00:01.00]改过这一句") {
		t.Fatalf("两条都要从文件补回: %q / %q / %q", restored.Lyrics, restored.LyricsTr, edited)
	}
	if len(keys) != 1 || keys[0] != editedKey {
		t.Fatalf("只有文件被改过的那条补扫,得到 %q", keys)
	}
	if lyricsImportRestoreCRCs != nil {
		t.Fatal("补回的校验值只用一次")
	}
}

// 加载时正文小文件缺了的条目,记下主缓存里那条的校验值交给启动导入。
func TestLoadRecordsCacheCRCOfMissingBodies(t *testing.T) {
	withTempLeanCache(t)
	resetBodyHealStateForTest(t)
	saveEnrichLoadFlags(t)
	savedRestoreCRCs := lyricsImportRestoreCRCs
	t.Cleanup(func() { lyricsImportRestoreCRCs = savedRestoreCRCs })
	const key = "Lyrimuse测试|缺正文|测试专辑"
	entry := enrichEntry{Lyrics: bt("[00:01.00]缺了正文小文件"), LyricsSource: lyricSourceKuwo}
	putEntriesForTest(enrichMapOf(map[string]enrichEntry{key: entry}))
	saveEnrichCache()
	if err := os.Remove(bodySidePath(enrichBodiesDir(), key)); err != nil {
		t.Fatal(err)
	}
	enrichMu.Lock()
	enrichCache = newEnrichMap(0)
	enrichMu.Unlock()
	loadEnrichCache(enrichPath)
	enrichMu.Lock()
	got, missing := lyricsImportRestoreCRCs[key], lyricsImportRestoreKeys[key]
	enrichMu.Unlock()
	if !missing || got != enrichBodyCRC(entry) {
		t.Fatalf("缺正文的条目要记下主缓存的校验值: missing=%v crc=%d want %d", missing, got, enrichBodyCRC(entry))
	}
}

// main.go 启动导入那一步用的是排除补回条目的那一版。
func TestStartupImportUsesRecheckVariant(t *testing.T) {
	src := string(mustRead(t, "main.go"))
	if !containsCode(src, `if keys := importLyricsFromFilesForRecheck(); len(keys) > 0 {`) {
		t.Error("main.go 启动导入要用 importLyricsFromFilesForRecheck,补回正文的条目不让迁移补扫")
	}
}
