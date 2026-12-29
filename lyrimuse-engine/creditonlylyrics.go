package main

import (
	"log"
	"strings"
)

// 存量里现在这份歌词只有署名(职员表、纯音乐占位)的条目:判只剩署名的那一套多认了几种排版(isCreditTableLine、英文职务行、
// 别的语言的占位整行)之后,这些在打分时就判废了,存量的由 resetCreditOnlyLyrics 清掉重新自动匹配。见 09 章决策 442。

const (
	migrationCreditOnlyLyrics        = "credit_only_lyrics"
	migrationCreditOnlyLyricsVersion = 2
)

// creditOnlyResetCandidate:动得了(lyricsResetEligible),现在这份歌词按现行判据只有署名。
func creditOnlyResetCandidate(e enrichEntry, pinned bool) bool {
	return lyricsResetEligible(e, pinned) && isCreditOnlyLRC(e.Lyrics.String())
}

// resetCreditOnlyLyrics:启动迁移。现在这份歌词只有署名的条目清成没解析过,交给补空扫描和播放时按现行打分重新自动匹配:
// 有源说纯音乐就标纯音乐,别家有词就换上,都没有就是无歌词。锁定、选过、校准过、选定来源、标了纯音乐的不动。清空那半段跟
// 决策 430 / 438 / 441 共用 resetWinnersWhere(判据只看正文,判决怎样都清)。位置紧跟 resetKuwoDurationMismatchLyrics
// (排在 importLyricsFromFiles 之后、exportLyricsFiles 之前)。挂水位、只跑一次。
func resetCreditOnlyLyrics() {
	scope := migrationScopeOf(migrationCreditOnlyLyrics, migrationCreditOnlyLyricsVersion).wholeLibraryOnly()
	if scope.skip() {
		return
	}
	pins := lyricsPinnedKeys() // 读文件,不能压在 enrichMu 里(见 lyricsPinnedKeys 头注)
	var list []lyricsResetPending
	enrichMu.Lock()
	for k, e := range scope.entries().all() {
		if creditOnlyResetCandidate(e, pins[k]) {
			list = append(list, lyricsResetPending{k, e})
		}
	}
	enrichMu.Unlock()
	reset, files := resetWinnersWhere(list, pins, creditOnlyResetCandidate, func(enrichEntry, *lyricsDecision) bool { return true })
	log.Printf("credit-only lyrics: reset %d entries whose lyrics are only credits for a new match, removed %d lyrics files: %s",
		len(reset), files, strings.Join(reset, "; "))
	scope.markDone(migrationCreditOnlyLyrics, migrationCreditOnlyLyricsVersion)
}
