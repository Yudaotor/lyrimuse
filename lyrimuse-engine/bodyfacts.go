package main

import "strings"

// 每次启动都要把全库正文看一遍的几步(migrateTranslationNotices、migrateWideWordGaps、migrateAccentSplits、
// migrateParenBackground)先问正文「有没有可能要改」。答案跟着正文(bodyBlob)记着,补正文时顺手算好:常驻引擎补完就把
// 正文放掉了,没有这几个标记,每一步都得把全库小文件再读一遍。见 15 章决策 223。
//
// 标记只能多报、不能漏报:报了「有」才去读正文、照原来的判据再判一遍。

// bodyFact 一段文字的一项标记。前三位说明哪一组算过了:逐字数据的判据要先摘出词条文字,跟别的正文分两组算。
type bodyFact uint32

const (
	bodyFactsLineKnown bodyFact = 1 << iota
	bodyFactsWordKnown
	bodyFactNotice    // 可能有译文声明行(stripTranslationNotices)
	bodyFactAccent    // 可能有重音拉丁字母(mayContainAccentLetter)
	bodyFactParen     // 有一行的括号段拆得出背景人声(parenBGLine)
	bodyFactAuxParen  // 有一行带时间戳、括号段清得掉(parenBGAuxLine),译文 / 罗马音用
	bodyFactLineWide  // 整份双空格隔词(wideWordGapText)
	bodyFactLineSplit // 有重音字母旁多切的空格(hasAccentSplitPoint)
	bodyFactWordWide  // 同上两项,当逐字数据看(yrcPlainLines 之后)
	bodyFactWordSplit
	bodyFactWordAccent
	bodyFactWordParen // 有一行逐字的括号段拆得出背景人声(parenBGYRCLine)
)

const bodyFactsOfWords = bodyFactWordWide | bodyFactWordSplit | bodyFactWordAccent | bodyFactWordParen

// lineFactsOf 当整行歌词 / 译文 / 纯文本看的那一组。
func lineFactsOf(s string) bodyFact {
	f := bodyFactsLineKnown
	if translationNoticeSuspect(s) {
		f |= bodyFactNotice
	}
	if mayContainAccentLetter(s) {
		f |= bodyFactAccent
		if hasAccentSplitPoint(s) {
			f |= bodyFactLineSplit
		}
	}
	if parenBGHasParen(s) {
		f |= parenFactsOf(s)
	}
	if wideWordGapText(s) {
		f |= bodyFactLineWide
	}
	return f
}

func parenFactsOf(s string) bodyFact {
	var f bodyFact
	for line := range strings.SplitSeq(s, "\n") {
		if !parenBGHasParen(line) {
			continue
		}
		stamps, end := parenBGLRCStamps(line)
		if len(stamps) == 0 {
			continue
		}
		text := strings.TrimSpace(line[end:])
		if _, _, ok := parenBGLine(text); ok {
			f |= bodyFactParen
		}
		if _, ok := parenBGAuxLine(text); ok {
			f |= bodyFactAuxParen
		}
	}
	return f
}

// wordFactsOf 当逐字数据看的那一组。
func wordFactsOf(s string) bodyFact {
	f := bodyFactsWordKnown
	for line := range strings.SplitSeq(s, "\n") {
		if !parenBGYRCMayHaveParen(line) {
			continue
		}
		if _, _, _, _, ok := parenBGYRCLine(line); ok {
			f |= bodyFactWordParen
			break
		}
	}
	accent, wide := mayContainAccentLetter(s), strings.Contains(s, "  ")
	if !accent && !wide {
		return f
	}
	if accent {
		f |= bodyFactWordAccent
	}
	text := yrcPlainLines(s)
	if accent && hasAccentSplitPoint(text) {
		f |= bodyFactWordSplit
	}
	if wide && wideWordGapText(text) {
		f |= bodyFactWordWide
	}
	return f
}

// noteFacts 正文在手时把 field 那一组标记算好记下。
func (t bodyText) noteFacts(s string, field bodyField) {
	if t.b == nil {
		return
	}
	if field == bodyFieldYRC {
		if bodyFact(t.b.fact.Load())&bodyFactsWordKnown == 0 {
			t.b.fact.Or(uint32(wordFactsOf(s)))
		}
	} else if bodyFact(t.b.fact.Load())&bodyFactsLineKnown == 0 {
		t.b.fact.Or(uint32(lineFactsOf(s)))
	}
}

// may 这段正文可能有 f(一项或几项里任意一项)。没算过的当场算;读不回来的当有,交给后面真读的那一步去报。
func (t bodyText) may(f bodyFact) bool {
	if t.b == nil {
		return false
	}
	known, field := bodyFactsLineKnown, bodyFieldLyrics
	if f&bodyFactsOfWords != 0 {
		known, field = bodyFactsWordKnown, bodyFieldYRC
	}
	if bodyFact(t.b.fact.Load())&known == 0 {
		s, err := t.load()
		if err != nil {
			return true
		}
		t.noteFacts(s, field)
	}
	return bodyFact(t.b.fact.Load())&f != 0
}
