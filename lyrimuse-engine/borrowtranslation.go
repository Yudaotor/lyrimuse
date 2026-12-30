package main

import (
	"sort"
	"strings"
	"unicode"
)

// 候选自己没有可用译文时借别的候选的译文(scoredLyricCandidateResult.LyricsTrFrom)。见 10 章决策 42。
//
// 译文是各源照自己正文的时间戳写的。借的时候先在供体那边按时间戳把译文配到正文行上,再按正文
// (normTimelineText 归一后逐字相同,剥掉演唱者标签)做 LCS 配到这一份的正文行上,译文挂到这一份那一行的原样时间戳下,
// App 按时间戳和原文把它贴回这一行。两边分行不同时(一句拆成两行),LCS 配上的两对之间再按「连着几行拼起来逐字
// 相同」成组(每边至多 borrowTranslationMaxGroup 行),供体那几行的译文接起来挂在这一份那组的第一行。配不上的行
// 不挂;配上的行不到这一份正文行数的 borrowTranslationMinShare 或不到 borrowTranslationMinLines 行,这个供体不用。
// 供体按名次挑第一个够数的,自己就是借来的不当供体。
//
// 外语歌各家的缩写、语气词写法不同,逐字相同的常不到六成。上面配完剩下的行,两边都只有字母文字(拉丁、西里尔、希腊)、
// 时刻差(扣掉逐字配上的那些行的整体时差)在 borrowLooseStampMs 以内、归一后的相似度到 borrowLooseMinSimilarity 的,
// 也算配上(borrowLooseGroups)。中日韩和别的文字不放宽:差一个字可能就是另一句。只有搬译文放宽,搬读音
// (borrowedRoma)仍只认逐字相同:读音描述的是供体那一行的每个字。见 10 章决策 125。
//   - 放在打分和排序之后:借来的译文不加 translation 那 +50,名次不变。
//   - 自己的译文对当前目标语言可用的不借;借来的整份还要过 usableValueAdd。
const (
	borrowTranslationMinShare     = 0.6
	borrowTranslationMinLines     = 4
	borrowTranslationStampSlackMs = 20
	borrowTranslationMaxGroup     = 3

	borrowLooseMinSimilarity = 0.8
	borrowLooseStampMs       = 1000
	// borrowLooseMinAnchors:逐字配上的不到这么多组时,整体时差不可信,不放宽。
	borrowLooseMinAnchors = 4
)

// lyricsTrSourceBorrowedPrefix + 供体源名 是借来的译文写进 enrichEntry.LyricsTrSource 的取值。
const lyricsTrSourceBorrowedPrefix = "borrowed:"

// lyricsTrSourceFor:把候选写进条目时 LyricsTrSource 填什么。自带的社区译文是空串。
func lyricsTrSourceFor(c *scoredLyricCandidateResult) string {
	if c.LyricsTrFrom == "" {
		return ""
	}
	return lyricsTrSourceBorrowedPrefix + c.LyricsTrFrom
}

type borrowLine struct {
	stamp string // 原样的时间戳,如 [01:02.34]
	ms    int
	norm  string
	text  string
}

// borrowLRCLines 把 LRC 展开成逐戳的行,按时刻排序;署名行和归一后为空的行不要。演唱者标签先认(isCreditLineWithSpeakers):
// 「男：」这种标签本身就是「短汉字 + 冒号」,先判署名会把整句对唱摘掉。
func borrowLRCLines(lrc string) []borrowLine {
	speakers := lyricSpeakerLabels(lrc)
	var out []borrowLine
	for _, line := range strings.Split(lrc, "\n") {
		stamps := lrcTimestampCaptureRe.FindAllStringSubmatch(line, -1)
		if len(stamps) == 0 {
			continue
		}
		text := strings.TrimSpace(replaceLRCTimestamps(line, ""))
		if text == "" || isCreditLineWithSpeakers(text, speakers) {
			continue
		}
		n := normTimelineText(timelineSungText(text, speakers))
		if n == "" {
			continue
		}
		for _, s := range stamps {
			out = append(out, borrowLine{stamp: s[0], ms: lrcStampMs(s), norm: n, text: text})
		}
	}
	sort.SliceStable(out, func(i, j int) bool { return out[i].ms < out[j].ms })
	return out
}

// borrowedTranslation 把供体的译文 donorTr(照 donorLyrics 的时间戳写的)搬到 lyrics 的时间轴上。
// 不够数时 ok 为假。纯函数。
func borrowedTranslation(lyrics, donorLyrics, donorTr string) (string, bool) {
	return borrowedLines(lyrics, donorLyrics, donorTr, true)
}

// borrowedRoma 同 borrowedTranslation,搬的是读音,正文只认逐字相同。
func borrowedRoma(lyrics, donorLyrics, donorRoma string) (string, bool) {
	return borrowedLines(lyrics, donorLyrics, donorRoma, false)
}

// borrowedLines 是上面两个的共用实现,loose 为真时剩下的行按 borrowLooseGroups 再配一遍。
func borrowedLines(lyrics, donorLyrics, donorTr string, loose bool) (string, bool) {
	own := borrowLRCLines(lyrics)
	donor := borrowLRCLines(donorLyrics)
	var trLines []borrowLine
	for _, line := range strings.Split(donorTr, "\n") {
		stamps := lrcTimestampCaptureRe.FindAllStringSubmatch(line, -1)
		text := strings.TrimSpace(replaceLRCTimestamps(line, ""))
		if text == "" {
			continue
		}
		for _, s := range stamps {
			trLines = append(trLines, borrowLine{ms: lrcStampMs(s), text: text})
		}
	}
	sort.SliceStable(trLines, func(i, j int) bool { return trLines[i].ms < trLines[j].ms })
	// 供体正文同一时刻有几行、译文也有几条时按先后一一配对;译文条数不够时后面那行沿用窗口里的第一条。
	donorTrText := make([]string, len(donor))
	used := make([]bool, len(trLines))
	for j, d := range donor {
		first := -1
		k := sort.Search(len(trLines), func(k int) bool { return trLines[k].ms >= d.ms-borrowTranslationStampSlackMs })
		for ; k < len(trLines) && trLines[k].ms <= d.ms+borrowTranslationStampSlackMs; k++ {
			if first < 0 {
				first = k
			}
			if !used[k] {
				break
			}
		}
		switch {
		case k < len(trLines) && trLines[k].ms <= d.ms+borrowTranslationStampSlackMs:
			used[k] = true
			donorTrText[j] = trLines[k].text
		case first >= 0:
			donorTrText[j] = trLines[first].text
		}
	}
	var out []string
	if tag := lrcOffsetTagRe.FindString(lyrics); tag != "" {
		out = append(out, tag)
	}
	n := 0
	groups := borrowLineGroups(own, donor)
	if loose {
		groups = borrowLooseGroups(own, donor, groups)
	}
	for _, g := range groups {
		var parts []string
		for j := g.donorFrom; j < g.donorTo; j++ {
			if donorTrText[j] != "" {
				parts = append(parts, donorTrText[j])
			}
		}
		if len(parts) == 0 {
			continue
		}
		out = append(out, own[g.ownFrom].stamp+strings.Join(parts, " "))
		n += g.ownTo - g.ownFrom
	}
	if n < borrowTranslationMinLines || float64(n) < borrowTranslationMinShare*float64(len(own)) {
		return "", false
	}
	return strings.Join(out, "\n"), true
}

// borrowGroup:这一份的 own[ownFrom:ownTo] 跟供体的 donor[donorFrom:donorTo] 是同一段正文。
type borrowGroup struct{ ownFrom, ownTo, donorFrom, donorTo int }

// borrowLineGroups:先按整行逐字相同做 LCS,再在相邻两对之间按拼接成组(borrowGapGroups)。按 ownFrom 升序。
func borrowLineGroups(own, donor []borrowLine) []borrowGroup {
	align := timelineLCSAlignFunc(len(own), len(donor), func(i, j int) bool { return own[i].norm == donor[j].norm })
	var out []borrowGroup
	oi, di := 0, 0
	for i, j := range align {
		if j < 0 {
			continue
		}
		out = append(out, borrowGapGroups(own, donor, oi, i, di, j)...)
		out = append(out, borrowGroup{i, i + 1, j, j + 1})
		oi, di = i+1, j+1
	}
	return append(out, borrowGapGroups(own, donor, oi, len(own), di, len(donor))...)
}

// borrowGapGroups:两边各自一段没配上的行,从头起逐组往后配:较短的一边往后接一行,直到两边拼出来逐字相同就成一组;
// 一边拼满 borrowTranslationMaxGroup 行或到了这段末尾还对不上就停,后面的不配。
func borrowGapGroups(own, donor []borrowLine, oi, oEnd, di, dEnd int) []borrowGroup {
	var out []borrowGroup
	for oi < oEnd && di < dEnd {
		a, b := own[oi].norm, donor[di].norm
		oj, dj := oi+1, di+1
		for a != b {
			switch {
			case len(a) < len(b) && oj < oEnd && oj-oi < borrowTranslationMaxGroup:
				a += own[oj].norm
				oj++
			case len(b) < len(a) && dj < dEnd && dj-di < borrowTranslationMaxGroup:
				b += donor[dj].norm
				dj++
			default:
				return out
			}
		}
		out = append(out, borrowGroup{oi, oj, di, dj})
		oi, di = oj, dj
	}
	return out
}

// borrowLooseGroups 在 groups(borrowLineGroups 的结果)每相邻两组之间剩下的行里,再配上写法略有出入的同一句
// (borrowLooseSimilarity),一行对一行、保持先后;有几种配法时取相似度之和最大的。返回并好的全部组,按 ownFrom 升序。
func borrowLooseGroups(own, donor []borrowLine, groups []borrowGroup) []borrowGroup {
	if len(groups) < borrowLooseMinAnchors {
		return groups
	}
	offsets := make([]int, len(groups))
	for k, g := range groups {
		offsets[k] = own[g.ownFrom].ms - donor[g.donorFrom].ms
	}
	sort.Ints(offsets)
	offsetMs := offsets[len(offsets)/2]
	var out []borrowGroup
	oi, di := 0, 0
	for _, g := range groups {
		out = append(out, borrowLooseGap(own, donor, oi, g.ownFrom, di, g.donorFrom, offsetMs)...)
		out = append(out, g)
		oi, di = g.ownTo, g.donorTo
	}
	return append(out, borrowLooseGap(own, donor, oi, len(own), di, len(donor), offsetMs)...)
}

// borrowLooseGap:own[oi:oEnd] 与 donor[di:dEnd] 之间按相似度之和最大的顺序对齐。
func borrowLooseGap(own, donor []borrowLine, oi, oEnd, di, dEnd, offsetMs int) []borrowGroup {
	n, m := oEnd-oi, dEnd-di
	if n <= 0 || m <= 0 {
		return nil
	}
	sim := make([][]float64, n)
	best := make([][]float64, n+1)
	best[n] = make([]float64, m+1)
	for i := n - 1; i >= 0; i-- {
		sim[i], best[i] = make([]float64, m), make([]float64, m+1)
		for j := m - 1; j >= 0; j-- {
			best[i][j] = max(best[i+1][j], best[i][j+1])
			if s := borrowLooseSimilarity(own[oi+i], donor[di+j], offsetMs); s > 0 {
				sim[i][j] = s
				best[i][j] = max(best[i][j], best[i+1][j+1]+s)
			}
		}
	}
	var out []borrowGroup
	for i, j := 0, 0; i < n && j < m; {
		switch {
		case sim[i][j] > 0 && best[i][j] == best[i+1][j+1]+sim[i][j]:
			out = append(out, borrowGroup{oi + i, oi + i + 1, di + j, di + j + 1})
			i, j = i+1, j+1
		case best[i][j] == best[i+1][j]:
			i++
		default:
			j++
		}
	}
	return out
}

// borrowLooseSimilarity:两行按放宽的规矩算不算同一句,算就给出相似度(2 × 最长公共子序列 / 两行字数之和),不算给 0。
// offsetMs 是 a 那一份比 b 那一份晚多少。
func borrowLooseSimilarity(a, b borrowLine, offsetMs int) float64 {
	if d := a.ms - b.ms - offsetMs; d > borrowLooseStampMs || -d > borrowLooseStampMs {
		return 0
	}
	if !alphabeticLine(a.norm) || !alphabeticLine(b.norm) {
		return 0
	}
	ra, rb := []rune(a.norm), []rune(b.norm)
	common := 0
	for _, j := range timelineLCSAlignFunc(len(ra), len(rb), func(i, j int) bool { return ra[i] == rb[j] }) {
		if j >= 0 {
			common++
		}
	}
	if s := 2 * float64(common) / float64(len(ra)+len(rb)); s >= borrowLooseMinSimilarity {
		return s
	}
	return 0
}

// alphabeticLine:归一后的一行里有字母,而且字母全是拉丁、西里尔、希腊字母。
func alphabeticLine(norm string) bool {
	letters := false
	for _, r := range norm {
		if !unicode.IsLetter(r) {
			continue
		}
		if !unicode.In(r, unicode.Latin, unicode.Cyrillic, unicode.Greek) {
			return false
		}
		letters = true
	}
	return letters
}

// applyBorrowedTranslations 给自己没有可用译文的候选借一份。results 已按名次排好;两条流水线都在排序之后调。
func applyBorrowedTranslations(results []scoredLyricCandidateResult) {
	target := features().LyricsTranslationLanguage
	if target == "" {
		return
	}
	for i := range results {
		r := &results[i]
		if r.Score < 0 || r.Lyrics == "" {
			continue
		}
		if usableTranslationForEntry(r.Lyrics, r.LyricsTr, r.LyricsTrLang, target) {
			continue
		}
		for j := range results {
			d := &results[j]
			// 供体没有译文就不解析两份正文去配对:每到一个源都要重排一次,多数候选不带译文。
			if j == i || d.Score < 0 || d.Lyrics == "" || d.LyricsTr == "" || d.LyricsTrFrom != "" || !d.lendable() {
				continue
			}
			tr, ok := borrowedTranslation(r.Lyrics, d.Lyrics, d.LyricsTr)
			if !ok {
				continue
			}
			if !usableTranslationForEntry(r.Lyrics, tr, d.LyricsTrLang, target) {
				continue
			}
			r.LyricsTr, r.LyricsTrLang, r.LyricsTrFrom = tr, d.LyricsTrLang, d.Source
			break
		}
	}
}

// gainBorrowedTranslation:条目自己没有可用译文、这一轮有候选借到了译文时,按条目自己的正文再对齐一次补进条目
// (正文没换、只差几个时间戳时也补得上,对不齐就不补)。升级重试与重新打分两条路在正文没换时调。
func gainBorrowedTranslation(e *enrichEntry, scored []scoredLyricCandidateResult) bool {
	target := myMemoryLangCode(features().LyricsTranslationLanguage)
	if target == "" || e.Instrumental || e.Lyrics.IsZero() || translationUsable(*e, target) {
		return false
	}
	for i := range scored {
		c := &scored[i]
		if c.Score < 0 || c.LyricsTrFrom == "" {
			continue
		}
		tr := c.LyricsTr
		if !e.Lyrics.EqualString(c.Lyrics) {
			var ok bool
			if tr, ok = borrowedTranslation(e.Lyrics.String(), c.Lyrics, c.LyricsTr); !ok {
				continue
			}
		}
		e.LyricsTr, e.LyricsTrLang, e.LyricsTrSource = bt(tr), c.LyricsTrLang, lyricsTrSourceFor(c)
		return true
	}
	return false
}
