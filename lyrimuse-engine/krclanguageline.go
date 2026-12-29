package main

import (
	"log"
	"slices"
	"strings"
)

// 存量修复:酷狗条目的逐字里留着的 `[language:<base64>]` 行。
//
// 取词时(kugouFetchLyric)先摘掉这一行、把里面的译文 / 音译两轨拆出来(splitKRCLanguageLine、krcLanguageTracks);之前存进缓存的
// 酷狗逐字里还留着它:YRCParser 跳过它,屏上看不出来,导出 .yrc 时带着几 KB 的 base64。这里按同一对函数摘掉;轨里有内容、条目
// 又没有译文 / 罗马音的,按装候选时同一套可用性判断(usableValueAdd、usableRomaForResult)补上,译文语言跟取词时一样记中文。
// 正文是用户给的、来源不是酷狗的不动。源头已经在取词时摘掉,运行期不再产生,挂水位、只跑一次。见 09 章决策 432。

// repairKRCLanguageLine 摘掉 e 逐字里的 `[language:]` 行、按需补译文和罗马音,返回改没改。target 是设置里的译文语言。
func repairKRCLanguageLine(e *enrichEntry, target string) bool {
	if e.LyricsSource != lyricSourceKugou || e.lyricsFromUser() || e.LyricsYRC.IsZero() {
		return false
	}
	yrc := e.LyricsYRC.String()
	if !strings.Contains(yrc, "[language:") {
		return false
	}
	b64, rest := splitKRCLanguageLine(yrc)
	if b64 == "" {
		return false
	}
	e.LyricsYRC = bt(rest)
	tr, roma := krcLanguageTracks(b64, rest)
	lyrics := e.Lyrics.String()
	if tr != "" && e.LyricsTr.IsZero() && e.LyricsTrSource == "" {
		if usableTranslationForEntry(lyrics, tr, "zh", target) {
			e.LyricsTr, e.LyricsTrLang = bt(tr), "zh"
		}
	}
	if roma != "" && e.LyricsRoma.IsZero() && usableRomaForResult(lyrics, roma) {
		e.LyricsRoma = bt(roma)
	}
	return true
}

// migrateKRCLanguageLines 对整个 enrich 缓存跑一遍 repairKRCLanguageLine。
//
// 位置(main.go):import 与 export 之间,紧跟 migrateKRCNegativeOffsets —— 改过的逐字、补上的译文和罗马音由 exportLyricsFiles
// 重写成文件,不然下次启动导入会把留着这一行的 .yrc 读回来。
func migrateKRCLanguageLines() {
	scope := migrationScopeOf(migrationKRCLanguageLines, migrationKRCLanguageLinesVersion)
	if scope.skip() {
		return
	}
	target := features().LyricsTranslationLanguage
	enrichMu.Lock()
	var fixed []string
	tr, roma := 0, 0
	for k, e := range scope.entries().all() {
		hadTr, hadRoma := !e.LyricsTr.IsZero(), !e.LyricsRoma.IsZero()
		if !repairKRCLanguageLine(&e, target) {
			continue
		}
		if !hadTr && !e.LyricsTr.IsZero() {
			tr++
		}
		if !hadRoma && !e.LyricsRoma.IsZero() {
			roma++
		}
		enrichCache.set(k, e)
		fixed = append(fixed, k)
	}
	if len(fixed) > 0 {
		enrichDirty = true // 同 migrateQRCLeftoverTokens:不置脏 saveEnrichCache 不写盘
	}
	enrichMu.Unlock()
	slices.Sort(fixed)
	log.Printf("krc language lines: removed the [language:] line from %d kugou word timings, filled in %d translations and %d romanizations%s",
		len(fixed), tr, roma, foreignWordTimingExamples(fixed))
	if len(fixed) > 0 {
		saveEnrichCache()
	}
	scope.markDone(migrationKRCLanguageLines, migrationKRCLanguageLinesVersion)
}
