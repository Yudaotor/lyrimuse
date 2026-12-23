package main

import (
	"log"
	"regexp"
	"strings"
	"unicode"
)

// 台语(闽南语)歌:不标普通话拼音。
//
// 汉字歌词按普通话出拼音,粤语歌出粤拼(jyutping.go)。台语歌按普通话拼音读是错的(「袂」台语读 bē,拼音标成 mèi;
// 「毋」读 m̄,标成 wú),所以认出是台语歌之后:歌词源自带的台语读音留着,普通话拼音清掉(hokkienroma.go);都没有时引擎按
// 台语词典标台罗(tailo.go);App 侧不现算(Romanizer / LyricsSyncEngine 的 songIsHokkien)。夹在歌里的日文、韩文行不受影响。
// 见 10 章决策 24、82、83。
//
// songLanguageHokkien 的取值 Swift 侧 EnrichCacheReader.swift 有一份同名常量,两边必须一致(hokkien_test.go 钉着)。
const songLanguageHokkien = "nan"

// hokkienMarkers:台语书写里的特有字 / 词,普通话歌词里几乎不用。简体转写之后「攏」「閣」会变成「拢」「阁」,两种都认。
// 「欲」「咧」「予」「遮」「較」「嘛」这类普通话 / 日文 / 粤语里也常见的字不收:单看它们,日文歌(欲しい)和
// 普通话歌(干嘛)会被成片误判。
var hokkienMarkers = []string{"阮", "袂", "毋", "佇", "伫", "恁", "𪜶", "佮", "攏", "拢", "厝", "遐", "閣", "阁", "按怎", "啥物"}

// hokkienSharedMarkers:hokkienMarkers 里普通话歌词偶尔也会用到的几个(楼阁、靠拢、遐想、伫立)。靠「两种特征」判定时,
// 至少要有一种不在这里 —— 否则一首普通话歌里「楼阁」「靠拢」各出现一次就会被判成台语。
var hokkienSharedMarkers = map[string]bool{"攏": true, "拢": true, "閣": true, "阁": true, "厝": true, "遐": true, "伫": true}

// hokkienSoloMarkers:单独出现就够说明问题的那几个 —— 任何一个出现 hokkienSoloMinCount 次以上也算台语歌
// (「阮」「拢」「按怎」是不少台语歌里仅有的特有字,只要求两种特征会漏掉它们)。
// 「厝」「阁」「遐」不在里面:普通话歌词里偶尔也用。
var hokkienSoloMarkers = []string{"阮", "袂", "毋", "按怎", "恁", "𪜶", "攏", "拢"}

const (
	hokkienMinKinds     = 2  // 至少这么多种特征字 / 词
	hokkienSoloMinCount = 3  // 或者 hokkienSoloMarkers 里任何一个出现这么多次
	hokkienMinHan       = 60 // 正文汉字少于这么多不判(样本太小)
	hokkienMaxKana      = 5  // 假名到这么多就是日文歌,不判
	hokkienMaxCantonese = 3  // 粤语特有字到这么多就是粤语歌,不判
)

var (
	lrcTagRe        = regexp.MustCompile(`\[[^\]]*\]`)
	cantoneseMarker = []rune("嘅咗唔冇啲喺嚟佢睇嘢咁")
)

// lyricsLookHokkien:这份歌词是不是台语歌。判据与阈值是拿本机 4371 首汉字歌词的缓存标定的,见 10 章决策 24。
// 只看正文:时间戳标签和带冒号的署名行(作词:/ 编曲:)去掉。
func lyricsLookHokkien(lyrics string) bool {
	text := strings.Join(lyricsBodyLines(lyrics), "")
	han, kana, canto := 0, 0, 0
	for _, r := range text {
		switch {
		case unicode.Is(unicode.Han, r):
			han++
		case unicode.In(r, unicode.Hiragana, unicode.Katakana):
			kana++
		}
	}
	for _, r := range cantoneseMarker {
		canto += strings.Count(text, string(r))
	}
	if han < hokkienMinHan || kana >= hokkienMaxKana || canto >= hokkienMaxCantonese {
		return false
	}
	kinds, anchored := 0, false
	for _, m := range hokkienMarkers {
		if strings.Contains(text, m) {
			kinds++
			anchored = anchored || !hokkienSharedMarkers[m]
		}
	}
	if kinds >= hokkienMinKinds && anchored {
		return true
	}
	for _, m := range hokkienSoloMarkers {
		if strings.Count(text, m) >= hokkienSoloMinCount {
			return true
		}
	}
	return false
}

// entrySongLanguage:条目的 SongLanguage。源上报了粤语、歌词是粤语口语(lyricsLookCantonese)、或者冠军自带的读音
// 在汉字行上是粤拼(romaLooksJyutping)就是粤语;否则歌词像台语就记台语;再否则照源上报的。歌词判出来的压过源上报的
// 「普通话」:平台常把台语歌、粤语独白标成国语。roma 是冠军候选自带的罗马音,不是引擎生成的。source 是冠军的来源
// (songLanguageFromScored 拿它认哪一条是冠军自己报的)。
func entrySongLanguage(source, lyrics, roma string, scored []scoredLyricCandidateResult) string {
	lang := songLanguageFromScored(scored, source)
	if lang != songLanguageCantonese && (lyricsLookCantonese(lyrics) || romaLooksJyutping(lyrics, roma)) {
		return songLanguageCantonese
	}
	if lang != songLanguageCantonese && lyricsLookHokkien(lyrics) {
		return songLanguageHokkien
	}
	return lang
}

// dropHokkienRoma:台语歌只留源自带的台语读音,普通话拼音和说明行清掉(hokkienSourceRoma)。用户手改过的歌词、读音不动。
func (e *enrichEntry) dropHokkienRoma() {
	if e.SongLanguage != songLanguageHokkien || e.LyricsRoma.IsZero() || e.lyricsHandEdited() || e.hasUserRoma() {
		return
	}
	if kept := hokkienSourceRoma(e.Lyrics.String(), e.LyricsRoma.String()); !e.LyricsRoma.EqualString(kept) {
		e.LyricsRoma = bt(kept)
	}
}

// migrateHokkienSongLanguage:存量条目补记台语、清掉普通话拼音,没有读音的台语歌标上台罗(maybeGenerateTailoRoma);
// 按上一份覆盖表标的台罗(跟 tailoPrevLRC 逐字相等、用户没手改)换成现在词典标的。
// 运行期在源头已经这样做(entrySongLanguage / dropHokkienRoma / shouldGenerateHelperRoma / maybeGenerateLookupRoma),
// 所以是一次性的,挂水位闸。
// 位置(main.go):import 与 export 之间 —— 清掉的罗马音由 exportLyricsFiles 同步成删掉对应的 .roma.lrc。
func migrateHokkienSongLanguage() {
	scope := migrationScopeOf(migrationHokkienSongLanguage, migrationHokkienSongLanguageVersion)
	if scope.skip() {
		return
	}
	enrichMu.Lock()
	marked, cleared, generated, regenerated := 0, 0, 0, 0
	prev := tailoPrevLRC()
	for k, e := range scope.entries() {
		if e.Lyrics.IsZero() || e.SongLanguage == songLanguageCantonese {
			continue
		}
		changed := false
		if e.SongLanguage != songLanguageHokkien {
			if !lyricsLookHokkien(e.Lyrics.String()) {
				continue
			}
			e.SongLanguage = songLanguageHokkien
			before := e.LyricsRoma
			e.dropHokkienRoma()
			if !e.LyricsRoma.Equal(before) {
				cleared++
			}
			marked++
			changed = true
		}
		if e.LyricsRoma.IsZero() {
			e.maybeGenerateTailoRoma()
			if !e.LyricsRoma.IsZero() {
				generated++
				changed = true
			}
		} else if !e.lyricsHandEdited() && e.LyricsRoma.EqualString(prev(e.Lyrics.String())) {
			if fresh := tailoLRC(e.Lyrics.String()); fresh != "" && !e.LyricsRoma.EqualString(fresh) {
				e.LyricsRoma = bt(fresh)
				regenerated++
				changed = true
			}
		}
		if changed {
			enrichCache[k] = e
		}
	}
	if marked+generated+regenerated > 0 {
		enrichDirty = true // 同 migrateQRCLeftoverTokens:不置脏 saveEnrichCache 不写盘
	}
	enrichMu.Unlock()
	if marked+generated+regenerated > 0 {
		log.Printf("hokkien song language: marked %d entries, cleared romanization on %d, generated Tai-lo on %d, regenerated Tai-lo on %d", marked, cleared, generated, regenerated)
		saveEnrichCache()
	}
	markMigrationDone(migrationHokkienSongLanguage, migrationHokkienSongLanguageVersion)
}
