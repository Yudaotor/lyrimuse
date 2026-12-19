package main

import (
	"context"
	"slices"
	"strings"
	"unicode"
)

// 方言歌(台语、粤语)配中文目标时的机翻。
//
// 汉字写的方言歌词配中文目标,单看文字系统跟目标是同一种语言(scriptIsTargetOnly),整组不送翻。条目记着这首歌的语种
// (SongLanguage,entrySongLanguage)时,这些行按方言送:只交给接得住这门方言的那几级(translationDialectEngines),
// 别的级别不送 —— 它们把台语当普通话,换个繁简写法就交回来。没有一级接得住(没开、没配好)时一行都不选,这首歌照旧
// 只翻夹在里面的外文行。方言行翻不翻得出来不拖累别的行:不进 1/3 门槛的分母,接它的那一级没回话也不算整首服务不可用。
// 新加一级接方言行时,它填完 out 要过 dropRestatedDialect(现在只有 machineTranslateLRCWithBase 的 default 分支接)。
// 见 10 章决策 118。

// translationDialectEngines:各门方言交给翻译来源列表里的哪几级。Apple 端上翻译、Microsoft、DeepL、小牛、Google、Bergamot
// 的语言表里都没有台语,只有大模型能翻。
var translationDialectEngines = map[string][]string{
	songLanguageHokkien:   {userKeyServiceLLM},
	songLanguageCantonese: {userKeyServiceLLM},
}

// translationDialect:语种是 songLang 的歌配 target 时,汉字行按哪门方言送翻;不按方言送时为空串。目标得是中文,
// 而且不是这门方言自己(粤语歌配粤语目标)。
func translationDialect(songLang, target string) string {
	base := translationLangBase(target)
	if base != "zh" && base != "yue" || songLang == base {
		return ""
	}
	if _, ok := translationDialectEngines[songLang]; !ok {
		return ""
	}
	return songLang
}

// activeTranslationDialect:translationDialect,外加此刻有一级接得住它(translationEngineReady)。
func activeTranslationDialect(songLang, target string) string {
	dialect := translationDialect(songLang, target)
	if dialect == "" || !slices.ContainsFunc(translationDialectEngines[dialect], translationEngineReady) {
		return ""
	}
	return dialect
}

// translationEngineReady:这一级在翻译来源列表里开着;自填密钥的几家和大模型还要配好了账号。
func translationEngineReady(engine string) bool {
	if !features().translationEngineOn(engine) {
		return false
	}
	switch engine {
	case userKeyServiceMicrosoft, userKeyServiceDeepL, userKeyServiceNiutrans, userKeyServiceLLM:
		a, ok := userKeyTranslateAccount(engine)
		return ok && userKeyTranslateEndpoints.forAccount(a) != ""
	}
	return true
}

// dialectLine:方言歌里这一行汉字歌词要不要送翻。台语歌整首都是台语写法;粤语歌多半按书面语写,书面语的行跟普通话
// 一样,只送带粤语口语字的行。
func dialectLine(dialect, text string) bool {
	switch dialect {
	case songLanguageHokkien:
		return true
	case songLanguageCantonese:
		return strings.ContainsAny(text, string(cantoneseMarker))
	}
	return false
}

// isDialectLine:text 是按方言送翻的行(selectTranslationWork 记在 sources.lines 里)。
func (w translationWork) isDialectLine(text string) bool {
	return w.dialect != "" && w.sources.lines[strings.TrimSpace(text)] == w.dialect
}

// engineTakesDialect:这一级接不接这首歌的方言行。
func (w translationWork) engineTakesDialect(engine string) bool {
	return slices.Contains(translationDialectEngines[w.dialect], engine)
}

// splitDialect 把 uniqueTexts 的下标 idx(升序)分成方言行和别的行,次序不变。
func (w translationWork) splitDialect(idx []int) (dialect, other []int) {
	if w.dialect == "" {
		return nil, idx
	}
	for _, k := range idx {
		if w.isDialectLine(w.uniqueTexts[k]) {
			dialect = append(dialect, k)
		} else {
			other = append(other, k)
		}
	}
	return dialect, other
}

// dialectOccurrences:idx 里的方言行在整首歌里一共出现几次(去重前的行数)。
func (w translationWork) dialectOccurrences(idx []int) int {
	dialect, _ := w.splitDialect(idx)
	n := 0
	for _, k := range dialect {
		n += len(w.occurrences[k])
	}
	return n
}

// mergeIndexes 把两份升序、互不重叠的下标并成一份升序的。
func mergeIndexes(a, b []int) []int {
	if len(b) == 0 {
		return a
	}
	out := append(slices.Clone(a), b...)
	slices.Sort(out)
	return out
}

// dropRestatedDialect 把 idx 里只是照抄原文的方言行译文(hanRestated)清成空串。接方言行的那一级填完 out 就过一遍,
// 后面的计数、留给下一级、拼译文都按清过的算。
func (w translationWork) dropRestatedDialect(idx []int, out []string) {
	for _, k := range idx {
		if out[k] != "" && hanRestated(w.uniqueTexts[k], out[k]) {
			out[k] = ""
		}
	}
}

// hanRestated:got 只是把 orig 换了个繁简写法、标点、空白或大小写。汉字译成汉字时没有外文字母可比(lineTranslated),
// 靠这一道认出照抄。只认整行相同,差一个字就算译文。
func hanRestated(orig, got string) bool {
	key := func(s string) string {
		var b strings.Builder
		for _, r := range toSimplified(s) {
			if unicode.IsLetter(r) || unicode.IsDigit(r) {
				b.WriteRune(unicode.ToLower(r))
			}
		}
		return b.String()
	}
	return key(orig) == key(got)
}

type translationSongLanguageKey struct{}

// withTranslationSongLanguage 给这一轮翻译带上歌的语种(条目的 SongLanguage)。machineTranslateLRCWithBase 按它定方言,
// 大模型的提示词按它写明源语言。
func withTranslationSongLanguage(ctx context.Context, songLang string) context.Context {
	if songLang == "" {
		return ctx
	}
	return context.WithValue(ctx, translationSongLanguageKey{}, songLang)
}

func translationSongLanguage(ctx context.Context) string {
	lang, _ := ctx.Value(translationSongLanguageKey{}).(string)
	return lang
}

// dialectTopUpMemo 记最近一次 dialectTopUpNeeded 的结论,理由同 translatableMemo。
var dialectTopUpMemo struct {
	key, lyrics, tr, target, dialect string
	result                           bool
}

// dialectTopUpNeeded:这条的机翻里一行方言行的译文都没有,而此刻有一级接得住这门方言 —— 翻的时候还没有这一级
// (后来才配上大模型),或者那一级当时没回话。这样的机翻对方言行不算数,要再翻一遍补上。社区译文、手改过的不算。
// 调用方持 enrichMu。
func dialectTopUpNeeded(e enrichEntry, key, target string) bool {
	if e.LyricsTrSource != lyricsTrSourceMachine || e.LyricsTr.IsZero() || e.Lyrics.IsZero() {
		return false
	}
	dialect := activeTranslationDialect(e.SongLanguage, target)
	if dialect == "" {
		return false
	}
	m := &dialectTopUpMemo
	lyrics, tr := e.Lyrics.String(), e.LyricsTr.String()
	if m.key == key && m.target == target && m.dialect == dialect && m.lyrics == lyrics && m.tr == tr {
		return m.result
	}
	m.key, m.lyrics, m.tr, m.target, m.dialect = key, lyrics, tr, target, dialect
	m.result = machineTranslationLacksDialect(key, lyrics, tr, target, dialect)
	return m.result
}

// machineTranslationLacksDialect:lyrics 里有按 dialect 送翻的行,而译文 tr 里一行都没有对上它们的时间戳。
func machineTranslationLacksDialect(key, lyrics, tr, target, dialect string) bool {
	artist, title, _ := splitEnrichKey(key)
	work := selectTranslationWork(lyrics, target, artist, title, dialect)
	have := map[string]bool{}
	for _, l := range parseLRCLines(tr) {
		have[l.tag] = true
	}
	found := false
	for k, text := range work.uniqueTexts {
		if !work.isDialectLine(text) {
			continue
		}
		found = true
		for _, i := range work.occurrences[k] {
			if have[work.lines[i].tag] {
				return false
			}
		}
	}
	return found
}
