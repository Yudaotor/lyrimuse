package main

import (
	"log"
	"slices"
	"strings"
)

// 纯文本是空的,来源名(plain_lyrics_source)就不能留着,不然条目看着像「有一份某某源的纯文本」。会把纯文本清成空串的
// 格式清洗(normalizeLyricText 把只有一行占位的正文当成没有歌词)改完正文都要调 dropDanglingPlainLyricsSource;
// 存量由 clearDanglingPlainLyricsSources 清。见 09 章决策 463。

// dropDanglingPlainLyricsSource:纯文本是空的就清掉它的来源名,返回改没改。
func dropDanglingPlainLyricsSource(e *enrichEntry) bool {
	if !e.PlainLyrics.IsZero() || e.PlainLyricsSource == "" {
		return false
	}
	e.setPlainLyrics(bodyText{}, "", lyricsCreditRecord{})
	return true
}

// clearDanglingPlainLyricsSources:启动迁移。纯文本是空的、来源名还在的条目清掉来源名;清完整条没有正文的,删掉它的正文
// 小文件(removeEmptiedLyricsBody,里面只剩被清掉的那一行占位)。不动别的字段,不改显示(纯文本本来就是空的)。用户导入的、
// 手改的、锁定的不动。位置在 migrateLyricLineEndings 之后。挂水位、只跑一次。
func clearDanglingPlainLyricsSources() {
	scope := migrationScopeOf(migrationDanglingPlainLyricsSource, migrationDanglingPlainLyricsSourceVersion)
	if scope.skip() {
		return
	}
	pins := lyricsPinnedKeys() // 读文件,不能压在 enrichMu 里(见 lyricsPinnedKeys 头注)
	var cleared []string
	enrichMu.Lock()
	for k, e := range scope.entries().all() {
		if e.PlainLyricsSource == importLyricsSource || e.ManualLyrics || pins[k] || !dropDanglingPlainLyricsSource(&e) {
			continue
		}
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
	log.Printf("dangling plain lyrics source: cleared the source name of %d entries whose plain text is empty: %s",
		len(cleared), strings.Join(cleared, "; "))
	scope.markDone(migrationDanglingPlainLyricsSource, migrationDanglingPlainLyricsSourceVersion)
}
