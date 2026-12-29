package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// 两道改正文的格式清洗把只剩一行占位的纯文本清成空串时,来源名一起清掉。条目取自本机数据:Grupo Alma Andina《Muriendo de Amor》
// 的 LyricFind 纯文本是「<not found>」,Prince《77 Beverly Park》的咪咕纯文本是「[00:00.00]暂无歌词」;真纯文本不动。
func TestLyricTextMigrationsDropEmptiedPlainSource(t *testing.T) {
	withTempMigrationState(t)
	withTempDecisionCache(t)
	const grupo, prince, real = "Grupo Alma Andina|Muriendo de Amor|Alma Andina - Single", "Prince|77 Beverly Park|LOtUSFLOW3R",
		"Trine Therkelsen|Om Lidt|Drømmenes Land 2"
	entityKey := "Lyrimuse测试|实体|测试专辑"
	enrichMu.Lock()
	enrichCache.set(grupo, enrichEntry{PlainLyrics: bt("<not found>"), PlainLyricsSource: lyricSourceLyricFind})
	enrichCache.set(prince, enrichEntry{PlainLyrics: bt("[00:00.00]暂无歌词\n"), PlainLyricsSource: lyricSourceMigu})
	enrichCache.set(real, enrichEntry{PlainLyrics: bt("Om lidt bliver her stille\r\nOm lidt er det forbi"), PlainLyricsSource: lyricSourceLyricFind})
	enrichCache.set(entityKey, enrichEntry{Lyrics: bt("[00:01.00]they&apos;re"), LyricsSource: lyricSourceKugou, PlainLyricsSource: lyricSourceLyricFind})
	enrichMu.Unlock()

	migrateLyricEntities()
	migrateLyricLineEndings()

	enrichMu.Lock()
	defer enrichMu.Unlock()
	for _, k := range []string{grupo, prince, entityKey} {
		if e := enrichCache.at(k); !e.PlainLyrics.IsZero() || e.PlainLyricsSource != "" {
			t.Errorf("%s:纯文本清成空之后来源名应一起清掉,得到 %q from %q", k, e.PlainLyrics.String(), e.PlainLyricsSource)
		}
	}
	if e := enrichCache.at(real); e.PlainLyrics.String() != "Om lidt bliver her stille\nOm lidt er det forbi" || e.PlainLyricsSource != lyricSourceLyricFind {
		t.Errorf("真纯文本只统一换行、来源不动,得到 %q from %q", e.PlainLyrics.String(), e.PlainLyricsSource)
	}
	if e := enrichCache.at(entityKey); e.Lyrics.String() != "[00:01.00]they're" || e.LyricsSource != lyricSourceKugou {
		t.Errorf("带时间轴的歌词照常解实体,得到 %q", e.Lyrics.String())
	}
}

// 存量:纯文本已经是空的、来源名还在的条目清掉来源名,整条没有正文的删掉只剩占位的正文小文件;有带时间轴歌词的只清来源名、
// 正文小文件留着;真纯文本、用户导入的、手改的、锁定的不动;记了水位不再跑;接线在 migrateLyricLineEndings 之后、
// exportLyricsFiles 之前。
func TestClearDanglingPlainLyricsSources(t *testing.T) {
	withTempMigrationState(t)
	dir := withTempDecisionCache(t)
	withLyricsDir(t)
	t.Setenv("LYRIMUSE_CONFIG_DIR", dir)
	t.Setenv("LYRIMUSE_CACHE_DIR", t.TempDir())
	savedPins := lyricsPinsPath
	lyricsPinsPath = filepath.Join(dir, "pins.json")
	t.Cleanup(func() {
		lyricsPinsPath = savedPins
		lyricsPins, lyricsPinsRead = nil, false
	})
	const pinnedKey = "Grupo Alma Andina|Muriendo de Amor|锁定"
	if err := os.WriteFile(lyricsPinsPath, []byte(`{"version":1,"pins":{"`+pinnedKey+`":1787650854}}`), 0o644); err != nil {
		t.Fatal(err)
	}
	lyricsPins, lyricsPinsRead = nil, false

	const grupo, timedKey, real = "Grupo Alma Andina|Muriendo de Amor|Alma Andina - Single", "Prince|77 Beverly Park|有带时间轴的歌词",
		"Trine Therkelsen|Om Lidt|Drømmenes Land 2"
	dangling := func() enrichEntry {
		return enrichEntry{PlainLyricsSource: lyricSourceLyricFind, CoverURL: "https://example.com/c.jpg", LyricsFillTS: 1794901784, LyricsFillCount: 5}
	}
	timed := dangling()
	timed.Lyrics, timed.LyricsSource = bt("[00:01.00]a\n[00:02.00]b\n[00:03.00]c"), lyricSourceQQ
	imported := dangling()
	imported.PlainLyricsSource = importLyricsSource
	manual := dangling()
	manual.ManualLyrics = true
	entries := enrichMapOf(map[string]enrichEntry{
		grupo:    dangling(),
		timedKey: timed,
		real:     {PlainLyrics: bt("Om lidt bliver her stille\nOm lidt er det forbi"), PlainLyricsSource: lyricSourceLyricFind},
		"Grupo Alma Andina|Muriendo de Amor|导入": imported,
		"Grupo Alma Andina|Muriendo de Amor|手改": manual,
		pinnedKey: dangling(),
	})
	// 先照原来的样子落一份带占位纯文本的正文小文件,再清空正文(格式清洗做的事),小文件留成孤儿。
	withPlaceholder := dangling()
	withPlaceholder.PlainLyrics = bt("<not found>")
	enrichMu.Lock()
	enrichCache.set(grupo, withPlaceholder)
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	enrichMu.Lock()
	for k, e := range entries.all() {
		enrichCache.set(k, e)
	}
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	if _, err := os.Stat(bodySidePath(enrichBodiesDir(), grupo)); err != nil {
		t.Fatalf("用例前提:正文小文件留着:%v", err)
	}

	clearDanglingPlainLyricsSources()

	wantCleared := map[string]bool{grupo: true, timedKey: true}
	enrichMu.Lock()
	for k, before := range entries.all() {
		e := enrichCache.at(k)
		if wantCleared[k] {
			if e.PlainLyricsSource != "" {
				t.Errorf("%s 的来源名应清掉,得到 %q", k, e.PlainLyricsSource)
			}
			if !e.Lyrics.EqualString(before.Lyrics.String()) || e.LyricsSource != before.LyricsSource || e.CoverURL != before.CoverURL ||
				e.LyricsFillTS != before.LyricsFillTS || e.LyricsFillCount != before.LyricsFillCount {
				t.Errorf("%s 别的字段不该动", k)
			}
			continue
		}
		if !e.PlainLyrics.EqualString(before.PlainLyrics.String()) || e.PlainLyricsSource != before.PlainLyricsSource {
			t.Errorf("%s 不该动,得到 %q from %q", k, e.PlainLyrics.String(), e.PlainLyricsSource)
		}
	}
	enrichMu.Unlock()
	if _, err := os.Stat(bodySidePath(enrichBodiesDir(), grupo)); !os.IsNotExist(err) {
		t.Errorf("只剩占位的正文小文件应删掉:%v", err)
	}
	if _, err := os.Stat(bodySidePath(enrichBodiesDir(), timedKey)); err != nil {
		t.Errorf("还有带时间轴歌词的,正文小文件留着:%v", err)
	}
	if !migrationDone(migrationDanglingPlainLyricsSource, migrationDanglingPlainLyricsSourceVersion) {
		t.Error("跑完应记上水位")
	}
	main := readTestdata(t, "main.go")
	step := strings.Index(main, `startupStep("clearDanglingPlainLyricsSources", clearDanglingPlainLyricsSources)`)
	prev := strings.Index(main, `startupStep("migrateLyricLineEndings"`)
	if step < 0 || prev < 0 || step < prev || step > strings.Index(main, `startupStep("exportLyricsFiles"`) {
		t.Error("main.go 应在 migrateLyricLineEndings 之后、exportLyricsFiles 之前跑 clearDanglingPlainLyricsSources")
	}

	enrichMu.Lock()
	enrichCache.set("Grupo Alma Andina|Muriendo de Amor|新来的", dangling())
	enrichMu.Unlock()
	clearDanglingPlainLyricsSources()
	enrichMu.Lock()
	defer enrichMu.Unlock()
	if enrichCache.at("Grupo Alma Andina|Muriendo de Amor|新来的").PlainLyricsSource == "" {
		t.Error("记了水位之后不该再清")
	}
}
