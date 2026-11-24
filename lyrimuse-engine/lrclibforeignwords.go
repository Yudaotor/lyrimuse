package main

import (
	"log"
	"slices"
	"strings"
)

// 存量修复:LRCLIB 条目里挂着的另一份词的逐字。
//
// lyricsfileExtrasFrom 取词时核对 lyricsfile 的正文跟同一条目的 syncedLyrics 是不是同一份词,对不上就逐字、罗马音、
// 假名标注都不要(09 章决策 413)。之前存进缓存的条目没过这道核对,逐字可能是同专辑另一个语言版本的词:App 有逐字时
// 整份改显示逐字那份,悬浮歌词显示的就是另一份词。
//
// 缓存里存的不是原始 lyricsfile,是转好的 YRC(lyricsfileYRC),所以按 YRC 每行的文字(yrcPlainLines)跟正文比,
// 判据跟取词时是同一个函数(wordTextsMatchSynced)。对不上的清掉这份逐字带来的东西,再交给重评按现行规则重选
// (dropForeignWordTiming)。来源不是 LRCLIB 的、正文是用户给的(lyricsFromUser)、校准过时间轴的不动。
//
// 源头已经在取词时拦下,运行期不再产生,幂等,所以挂水位闸、只跑一次(见 startupmigration.go)。见 09 章决策 415。

// lrclibWordTimingForeign:这条的歌词来自 LRCLIB、带逐字,逐字的正文跟逐行正文不是同一份词。
func lrclibWordTimingForeign(e enrichEntry) bool {
	if e.LyricsSource != lyricSourceLRCLIB || e.LyricsYRC.IsZero() || e.Lyrics.IsZero() {
		return false
	}
	return !wordTextsMatchSynced(strings.Split(yrcPlainLines(e.LyricsYRC.String()), "\n"), e.Lyrics.String())
}

// dropForeignWordTiming 清掉 lyricsfile 带进来的三样:逐字(连同从它拆出来的背景人声)、罗马音、正文里的 `[kana:]` 行;
// 罗马音是在歌词文件夹里手改的(exportRomaPinned)留着。打分版本和重评计数清零:这份是带着现在不认的逐字加分选出来的,
// needsLyricsRescore 在下次播放时按现行规则重选。逐字已经清掉,rescoreWouldLoseWordTiming 不会再为它留住这份。
func (e *enrichEntry) dropForeignWordTiming() {
	e.LyricsYRC, e.LyricsBG = bodyText{}, bodyText{}
	if e.LyricsRomaExportRules != exportRomaPinned {
		e.LyricsRoma = bodyText{}
		e.LyricsRomaExport, e.LyricsRomaExportSrc, e.LyricsRomaExportRules = nil, 0, 0
		e.LyricsKanaRomaFor = ""
	}
	if lyrics := e.Lyrics.String(); strings.Contains(lyrics, "[kana:") {
		e.Lyrics = bt(withoutKanaLines(lyrics))
	}
	e.LyricsScoringVersion, e.LyricsScoringRevision = 0, 0
	e.LyricsRescoreCount, e.LyricsRescoreTS, e.LyricsRescoreVersion, e.LyricsRescoreRevision = 0, 0, 0, 0
}

// foreignWordTimingExamples:日志里点名的前几条。
func foreignWordTimingExamples(keys []string) string {
	if len(keys) == 0 {
		return ""
	}
	return ": " + strings.Join(keys[:min(len(keys), 5)], "; ")
}

// withoutKanaLines 去掉整行是 `[kana:…]` 的行。
func withoutKanaLines(lrc string) string {
	lines := strings.Split(lrc, "\n")
	out := lines[:0]
	for _, line := range lines {
		s := strings.TrimSpace(line)
		if strings.HasPrefix(s, "[kana:") && strings.HasSuffix(s, "]") {
			continue
		}
		out = append(out, line)
	}
	return strings.Join(out, "\n")
}

// migrateLRCLIBForeignWordTiming 对整个 enrich 缓存跑一遍 lrclibWordTimingForeign。
//
// 位置(main.go):import 与 export 之间 —— 清掉的逐字、罗马音由 exportLyricsFiles 同步成删掉 .yrc / .roma.lrc,
// 不然下次启动导入会把留下的文件读回来;排在逐字那几道存量修复之前,它们不用再修这些马上要换掉的逐字。
func migrateLRCLIBForeignWordTiming() {
	scope := migrationScopeOf(migrationLRCLIBForeignWordTiming, migrationLRCLIBForeignWordTimingVersion)
	if scope.skip() {
		return
	}
	pins := lyricsPinnedKeys() // 读文件,不能压在 enrichMu 里(见 lyricsPinnedKeys 头注)
	enrichMu.Lock()
	checked := 0
	var dropped []string
	for k, e := range scope.entries() {
		if e.LyricsSource != lyricSourceLRCLIB || e.LyricsYRC.IsZero() {
			continue
		}
		checked++
		if e.lyricsFromUser() || pins[k] || !lrclibWordTimingForeign(e) {
			continue
		}
		e.dropForeignWordTiming()
		enrichCache[k] = e
		dropped = append(dropped, k)
	}
	if len(dropped) > 0 {
		enrichDirty = true // 同 migrateQRCLeftoverTokens:不置脏 saveEnrichCache 不写盘
	}
	enrichMu.Unlock()
	slices.Sort(dropped)
	log.Printf("lrclib foreign word timing: checked %d lrclib entries with word timing, dropped it on %d whose words are not their lyrics (re-picked on next play)%s",
		checked, len(dropped), foreignWordTimingExamples(dropped))
	if len(dropped) > 0 {
		saveEnrichCache()
	}
	markMigrationDone(migrationLRCLIBForeignWordTiming, migrationLRCLIBForeignWordTimingVersion)
}
