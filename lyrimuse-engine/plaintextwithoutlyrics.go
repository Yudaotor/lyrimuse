package main

import (
	"log"
	"slices"
	"strings"
)

// 存量里自动兜底采纳的纯文本其实没有歌词(plainTextWithoutLyrics:只有歌名、占位、署名,或者是一份 XML / JSON 源码)的条目,由
// clearPlainTextWithoutLyrics 把这份纯文本清掉。见 09 章决策 449、533。

const (
	migrationPlainTextWithoutLyrics        = "plain_text_without_lyrics"
	migrationPlainTextWithoutLyricsVersion = 2
)

// plainTextClearCandidate:条目上的纯文本按现行判据里面没有歌词。用户导入的、选定了来源的、锁定的不动;判据里的歌名取条目 key
// 的歌名(源给的歌名没存)。
func plainTextClearCandidate(key string, e enrichEntry, pinned bool) bool {
	if e.PlainLyrics.IsZero() || e.PlainLyricsSource == importLyricsSource || e.LyricsSourceChoice != "" || pinned || e.ManualLyrics {
		return false
	}
	_, title, _ := splitEnrichKeyForSearch(key)
	return plainTextWithoutLyrics(e.PlainLyrics.String(), title)
}

// clearPlainTextWithoutLyrics:启动迁移。按 plainTextClearCandidate 清掉条目上的纯文本(连同来源),别的字段不动(清掉的是源码时
// 退避一起归零):没有带时间轴歌词的条目变回「无歌词」,补空照原来的退避重搜,新的一轮也不会再收下这种纯文本。纯文本不导出歌词文件,只删变空的正文小文件。
// 位置在 demoteLowConfidenceLyrics(它会写下纯文本)之后、exportLyricsFiles 之前。挂水位、只跑一次。
func clearPlainTextWithoutLyrics() {
	scope := migrationScopeOf(migrationPlainTextWithoutLyrics, migrationPlainTextWithoutLyricsVersion).wholeLibraryOnly()
	if scope.skip() {
		return
	}
	pins := lyricsPinnedKeys() // 读文件,不能压在 enrichMu 里(见 lyricsPinnedKeys 头注)
	var cleared []string
	enrichMu.Lock()
	for k, e := range scope.entries().all() {
		if !plainTextClearCandidate(k, e, pins[k]) {
			continue
		}
		cancelInFlightEnrichLocked(k)
		if lyricTextIsMarkup(e.PlainLyrics.String()) {
			// 源码多半来自文件标签,里面的 TTML 现在解析得出来:下次放到就补,不等退避。
			e.LyricsFillTS, e.LyricsFillCount = 0, 0
		}
		e.setPlainLyrics(bodyText{}, "", lyricsCreditRecord{})
		enrichCache.set(k, e)
		cleared = append(cleared, k)
	}
	if len(cleared) > 0 {
		enrichDirty = true
	}
	enrichMu.Unlock()
	slices.Sort(cleared)
	if len(cleared) > 0 {
		saveEnrichCache()
	}
	for _, k := range cleared {
		removeEmptiedLyricsBody(k)
	}
	log.Printf("plain text without lyrics: cleared %d plain texts that are only the title, a placeholder, credits or markup: %s",
		len(cleared), strings.Join(cleared, "; "))
	scope.markDone(migrationPlainTextWithoutLyrics, migrationPlainTextWithoutLyricsVersion)
}
