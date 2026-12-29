package main

import (
	"slices"
	"strings"
	"sync"
)

// 常驻引擎加载主缓存、补正文时顺手收下的重音词,给 migrateAccentSplits 用:正文补完就不在内存里,没有它,建第二级证据词表、
// 判哪几首真有空格要删,都得把有重音字母的歌的小文件再读一遍。只活到那一步做完。见 15 章决策 223。

// accentNote 一段正文里的重音词。
type accentNote struct {
	words []string // accentWordSet.addText 收下的词。整行歌词的才留,逐字的并进 accentNotes.wordTimed
	joins []string // 去掉某处可疑空格之后拼出来的词:修这段文字时会拿去问证据的全部
}

type accentNoteKey struct {
	b     *bodyBlob
	field bodyField
}

type accentNotes struct {
	mu        sync.Mutex
	texts     map[accentNoteKey]accentNote
	wordTimed accentWordSet     // 全部逐字数据里的重音词
	interned  map[string]string // 同一个词全库共用一份
}

var (
	accentNotesMu   sync.Mutex
	accentNotesOpen *accentNotes
)

// noteAccents 收下 t 的重音词。text 可以指着调用方要复用的缓冲区,留下的词都另拷过。
func noteAccents(t bodyText, text string, field bodyField) {
	if !mayContainAccentLetter(text) {
		return
	}
	words, joins := accentWordSet{}, accentWordSet{}
	collect := func(w string) bool {
		joins[w] = struct{}{}
		return false
	}
	if field == bodyFieldYRC {
		if yrcHasHeadlessTimedLine(text) {
			return // 逐行文字(yrcPlainLines)不含这一行,修的时候却会看它:不记,到时读正文判
		}
		plain := yrcPlainLines(text)
		words.addText(plain)
		if hasAccentSplitPoint(plain) {
			repairAccentSplitYRC(text, collect)
		}
	} else {
		words.addText(text)
		repairAccentSplitLRC(text, collect)
	}

	accentNotesMu.Lock()
	if accentNotesOpen == nil {
		accentNotesOpen = &accentNotes{texts: map[accentNoteKey]accentNote{}, wordTimed: accentWordSet{}, interned: map[string]string{}}
	}
	n := accentNotesOpen
	accentNotesMu.Unlock()

	n.mu.Lock()
	defer n.mu.Unlock()
	note := accentNote{joins: n.intern(joins)}
	if field == bodyFieldYRC {
		for _, w := range n.intern(words) {
			n.wordTimed[w] = struct{}{}
		}
	} else {
		note.words = n.intern(words)
	}
	n.texts[accentNoteKey{t.b, field}] = note
}

func (n *accentNotes) intern(set accentWordSet) []string {
	if len(set) == 0 {
		return nil
	}
	out := make([]string, 0, len(set))
	for w := range set {
		kept, ok := n.interned[w]
		if !ok {
			kept = strings.Clone(w)
			n.interned[kept] = kept
		}
		out = append(out, kept)
	}
	return out
}

// takeAccentNotes 交出收下的并清空;没收过是 nil,各方法照样能调。
func takeAccentNotes() *accentNotes {
	accentNotesMu.Lock()
	defer accentNotesMu.Unlock()
	n := accentNotesOpen
	accentNotesOpen = nil
	return n
}

func (n *accentNotes) of(t bodyText, field bodyField) (accentNote, bool) {
	if n == nil {
		return accentNote{}, false
	}
	note, ok := n.texts[accentNoteKey{t.b, field}]
	return note, ok
}

// mayRepair 这一条有没有可能删空格:拼出来的词在证据里一个都没有,就一定不删。证据放宽成 cached(全库整行歌词,含它自己的)
// 加全库逐字数据,只会多报。没收过的(补正文之后又改过的)一律当有。
func (n *accentNotes) mayRepair(e *enrichEntry, cached accentWordSet) bool {
	line, ok := n.of(e.Lyrics, bodyFieldLyrics)
	if !ok && e.Lyrics.may(bodyFactAccent) {
		return true
	}
	word, ok := n.of(e.LyricsYRC, bodyFieldYRC)
	if !ok && e.LyricsYRC.may(bodyFactWordAccent) {
		return true
	}
	attested := func(w string) bool { return cached.has(w) || n.wordTimed.has(w) }
	return slices.ContainsFunc(line.joins, attested) || slices.ContainsFunc(word.joins, attested)
}

// yrcHasHeadlessTimedLine 有没有带词条、行头却认不出的行。
func yrcHasHeadlessTimedLine(yrc string) bool {
	for line := range strings.SplitSeq(yrc, "\n") {
		if strings.HasPrefix(line, "[") && strings.Contains(line, "(") && !yrcLineTimeRegex.MatchString(line) {
			return true
		}
	}
	return false
}
