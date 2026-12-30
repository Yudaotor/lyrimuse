package main

import (
	"log"
	"strings"
	"unicode"
	"unicode/utf8"
)

// 整份歌词的词间几乎全隔着两个空格(`Heard  about  the  party  now`),显示出来词距像空了两格。
// 这样的整行歌词或逐字数据,把词与词之间连着的多个空格压成一个。
//
// 判据按整份文本(整行歌词、逐字各算各的)统计,不按行:中文平台常拿两个空格代替逗号断句
// (`Liar  liar  you're such a great big liar`、`烟火  跟我`),那是夹在单空格中间的有意分隔,不压。
// 只数、只压两边都是用空格分词的文字(ASCII 可见字符、拉丁 / 西里尔 / 希腊字母)之间的空格;
// 挨着中日韩、泰文等的空格不算也不动。只删空格:词条不合并、时间不动。见 09 章决策 429。

const (
	wideWordGapMinGaps  = 8   // 双空格的词间空隙至少这么多处,短文本不判
	wideWordGapMinShare = 0.8 // 双空格占全部词间空隙的比例
)

// wideGapRune:空格两边的这个字是不是用空格分词的文字。
func wideGapRune(r rune) bool {
	if r < utf8.RuneSelf {
		return r > ' ' && r != 0x7F
	}
	return unicode.In(r, unicode.Latin, unicode.Cyrillic, unicode.Greek)
}

// wideWordGaps 对一行文字里每一段两边都是 wideGapRune 的空格调用 fn(起点字节下标, 空格个数)。
func wideWordGaps(line string, fn func(at, n int)) {
	for i := 0; i < len(line); {
		if line[i] != ' ' {
			i++
			continue
		}
		j := i
		for j < len(line) && line[j] == ' ' {
			j++
		}
		if i > 0 && j < len(line) {
			prev, _ := utf8.DecodeLastRuneInString(line[:i])
			next, _ := utf8.DecodeRuneInString(line[j:])
			if wideGapRune(prev) && wideGapRune(next) {
				fn(i, j-i)
			}
		}
		i = j
	}
}

// wideWordGapText:这份文字(一行一句,不带时间戳也行)是不是整份都用双空格隔词。
func wideWordGapText(text string) bool {
	if !strings.Contains(text, "  ") {
		return false
	}
	single, multi := 0, 0
	for _, line := range strings.Split(text, "\n") {
		wideWordGaps(line, func(_, n int) {
			if n == 1 {
				single++
			} else {
				multi++
			}
		})
	}
	return multi >= wideWordGapMinGaps && float64(multi) >= wideWordGapMinShare*float64(single+multi)
}

// wideWordGapDrops:一行文字里该删的空格的字节下标,升序。每段多个空格留第一个。
func wideWordGapDrops(line string) []int {
	var drops []int
	wideWordGaps(line, func(at, n int) {
		for k := 1; k < n; k++ {
			drops = append(drops, at+k)
		}
	})
	return drops
}

// collapseWideWordGapsLRC:整行歌词(LRC 或纯文本)整份是双空格隔词时压成单空格。返回结果与是否改过。
func collapseWideWordGapsLRC(lrc string) (string, bool) {
	if !wideWordGapText(lrc) {
		return lrc, false
	}
	lines := strings.Split(lrc, "\n")
	changed := false
	for i, line := range lines {
		if isLRCMetaTagLine(line) {
			continue
		}
		if drops := wideWordGapDrops(line); len(drops) > 0 {
			lines[i] = deleteBytesAt(line, drops)
			changed = true
		}
	}
	if !changed {
		return lrc, false
	}
	return strings.Join(lines, "\n"), true
}

// collapseWideWordGapsYRC:逐字数据整份是双空格隔词时压成单空格。一行的文字 = 各词条文字依次拼起来,
// 删的空格落在哪个词条就从哪个词条里删;会把词条删空的那个空格留着。
func collapseWideWordGapsYRC(yrc string) (string, bool) {
	if !strings.Contains(yrc, "  ") || !wideWordGapText(yrcPlainLines(yrc)) {
		return yrc, false
	}
	lines := strings.Split(yrc, "\n")
	changed := false
	for li, line := range lines {
		if !strings.HasPrefix(line, "[") {
			continue
		}
		locs := yrcWordTokenRe.FindAllStringIndex(line, -1)
		if len(locs) == 0 {
			continue
		}
		var text strings.Builder
		inLine := make([]int, len(locs)) // 词条文字在 line 里的起点
		inText := make([]int, len(locs)) // 词条文字在拼起来的文字里的起点
		left := make([]int, len(locs))   // 词条文字删到现在还剩几个字节
		for i, m := range locs {
			end := len(line)
			if i+1 < len(locs) {
				end = locs[i+1][0]
			}
			inLine[i], inText[i], left[i] = m[1], text.Len(), end-m[1]
			text.WriteString(line[m[1]:end])
		}
		var at []int
		k := 0
		for _, d := range wideWordGapDrops(text.String()) {
			for k+1 < len(locs) && inText[k+1] <= d {
				k++
			}
			if left[k] > 1 {
				at = append(at, inLine[k]+d-inText[k])
				left[k]--
			}
		}
		if len(at) == 0 {
			continue
		}
		lines[li] = deleteBytesAt(line, at)
		changed = true
	}
	if !changed {
		return yrc, false
	}
	return strings.Join(lines, "\n"), true
}

// collapseCandidateWideWordGaps 就地压一批候选的整行歌词与逐字数据,各看各的判据。
// 调用时机(enrich.go):候选装配完、repairCandidateAccentSplits 之前 —— 那一步只认单个空格两边的拼法。
func collapseCandidateWideWordGaps(candidates []lyricCandidate) {
	for i := range candidates {
		c := &candidates[i]
		if fixed, ok := collapseWideWordGapsLRC(c.lyrics); ok {
			c.lyrics = fixed
		}
		if fixed, ok := collapseWideWordGapsYRC(c.wordTimingYRC); ok {
			c.wordTimingYRC = fixed
		}
	}
}

// migrateWideWordGaps 把存量条目压一遍;手改过的不碰。手动选定的指纹跟着换成新正文的(同 migrateAccentSplits)。
//
// 位置(main.go):migrateYRCWhitespaceTokens 之后(纯空白词条先并进前一个词,这里才看得到词条里连着的空格)、
// migrateAccentSplits 之前,都夹在 import 与 export 之间。不加水位:正文上的标记(bodyfacts.go)说不用压的,一个字节都不看。
func migrateWideWordGaps() {
	enrichMu.Lock()
	fixed := 0
	for k, e := range enrichCache.brief() {
		if e.ManualLyrics || (!e.Lyrics.may(bodyFactLineWide) && !e.LyricsYRC.may(bodyFactWordWide)) {
			continue
		}
		lrc, lrcChanged := collapseWideWordGapsLRC(e.Lyrics.String())
		yrc, yrcChanged := collapseWideWordGapsYRC(e.LyricsYRC.String())
		if !lrcChanged && !yrcChanged {
			continue
		}
		e = enrichCache.at(k)
		e.rebindLyricsConfirmation(lrc)
		if lrcChanged && e.ManualPickSHA != "" && e.ManualPickSHA == manualPickFingerprint(e.Lyrics.String()) {
			e.ManualPickSHA = manualPickFingerprint(lrc)
		}
		e.Lyrics, e.LyricsYRC = bt(lrc), bt(yrc)
		enrichCache.set(k, e)
		fixed++
	}
	if fixed > 0 {
		enrichDirty = true // 同 migrateAccentSplits:不置脏 saveEnrichCache 不写盘
	}
	enrichMu.Unlock()
	if fixed > 0 {
		log.Printf("wide word gap repair: fixed %d entries", fixed)
		saveEnrichCache()
	}
}
