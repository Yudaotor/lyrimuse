package main

import (
	"context"
	"log"
	"strings"
	"unicode"
)

// 台语歌的读音:先用歌词源自带的台语读音(台罗、白话字、各平台自己的拼法),都没有时引擎按词典标一份台罗(tailo.go
// maybeGenerateTailoRoma)。生成的那份跟 tailoLRCMemo(正文) 逐字相等来认(hokkienRomaReplaceable),歌词源的读音到了就换掉它。
//
// 源给台语歌的读音有两种:台语读音(网易云、QQ 音乐的部分歌),和照普通话念的拼音(Apple Music 这类)。前一种留着,
// 后一种清掉(hokkienSourceRoma)。冠军自己没有台语读音时,向同一轮里正文相同的别家借(borrowHokkienRoma);
// 存量条目播放到时补问一次(backfillHokkienRoma)。App 侧由「标注读音的语言」里的「闽南语」决定显不显示。
// 见 10 章决策 24、82、83。

// 普通话拼音的判据只看正文是汉字的那几行对着的读音音节:音节少于 hokkienRomaMinSyllables 不判(当作台语读音留着);
// zh / sh / x / r 开头的占到 hokkienMandarinInitialShare,或者整个音节就是普通话音节的占到 hokkienMandarinSyllableShare,
// 就是普通话拼音。台语读音没有这几个声母(QQ 把 ch 写成 q,所以 ch、q 不算),普通话拼音几乎每个音节都在音节表里。
const (
	hokkienRomaMinSyllables      = 8
	hokkienMandarinInitialShare  = 0.04
	hokkienMandarinSyllableShare = 0.9
)

// lrcTextByCentisecond:每个时间标签(按 10 毫秒取整,对得上三位和两位小数两种写法)对应的那行正文,去掉标签和首尾空白,
// 空行不记;同一时刻有几行只记第一行。
func lrcTextByCentisecond(lrc string) map[int]string {
	out := map[int]string{}
	for _, raw := range strings.Split(lrc, "\n") {
		m := lrcLinePattern.FindStringSubmatch(raw)
		if m == nil {
			continue
		}
		text := strings.TrimSpace(m[2])
		if text == "" {
			continue
		}
		for _, s := range lrcTimestampCaptureRe.FindAllStringSubmatch(m[1], -1) {
			if k := lrcStampMs(s) / 10; out[k] == "" {
				out[k] = text
			}
		}
	}
	return out
}

// hokkienRomaSyllable:读音里的一个词规整成可比的音节:去两头标点、转小写、去声调符号(含台罗的组合符号)、ü 记成 v。
// 规整完不是纯 ASCII、或者不以字母开头的返回空串。
func hokkienRomaSyllable(w string) string {
	w = strings.Trim(w, ".,!?;:()[]\"'，。！？、…-")
	w = strings.ToLower(w)
	w = strings.NewReplacer("ü", "v", "ǖ", "v", "ǘ", "v", "ǚ", "v", "ǜ", "v").Replace(w)
	w = strings.Map(func(r rune) rune {
		if unicode.Is(unicode.Mn, r) {
			return -1
		}
		return r
	}, foldDiacritics(w))
	if w == "" || w[0] < 'a' || w[0] > 'z' {
		return ""
	}
	for i := 0; i < len(w); i++ {
		if w[i] >= 0x80 {
			return ""
		}
	}
	return w
}

// hanLineRomaSyllables:正文里有汉字、没有拉丁字母的行,同一时刻那行读音的音节。
func hanLineRomaSyllables(lyrics, roma string) []string {
	romaAt := lrcTextByCentisecond(roma)
	var out []string
	for k, text := range lrcTextByCentisecond(lyrics) {
		r, ok := romaAt[k]
		if !ok || !strings.ContainsFunc(text, isHanRune) || strings.ContainsFunc(text, isASCIILetter) {
			continue
		}
		for _, w := range strings.Fields(r) {
			if s := hokkienRomaSyllable(w); s != "" {
				out = append(out, s)
			}
		}
	}
	return out
}

// romaLooksMandarinForHokkien:台语歌的这份读音是照普通话念的拼音。判据见上面的常量。
func romaLooksMandarinForHokkien(lyrics, roma string) bool {
	syl := hanLineRomaSyllables(lyrics, roma)
	if len(syl) < hokkienRomaMinSyllables {
		return false
	}
	initials, valid := 0, 0
	for _, s := range syl {
		if strings.HasPrefix(s, "zh") || strings.HasPrefix(s, "sh") || s[0] == 'x' || s[0] == 'r' {
			initials++
		}
		if mandarinSyllables[s] {
			valid++
		}
	}
	n := float64(len(syl))
	return float64(initials) >= n*hokkienMandarinInitialShare || float64(valid) >= n*hokkienMandarinSyllableShare
}

// dropRomaNoteLines:去掉读音里不是读音的说明行(QQ 音乐开头的「以下音译标注由AI工具生产」):这行读音带汉字,而同一时刻的
// 正文里没有这一行、或者这行读音的汉字一半以上不在那行正文里。
func dropRomaNoteLines(lyrics, roma string) string {
	lyricsAt := lrcTextByCentisecond(lyrics)
	lines := strings.Split(roma, "\n")
	kept := lines[:0:0]
	for _, raw := range lines {
		m := lrcLinePattern.FindStringSubmatch(raw)
		if m == nil || !strings.ContainsFunc(m[2], isHanRune) {
			kept = append(kept, raw)
			continue
		}
		body := ""
		if s := lrcTimestampCaptureRe.FindStringSubmatch(m[1]); s != nil {
			body = lyricsAt[lrcStampMs(s)/10]
		}
		han, missing := 0, 0
		for _, r := range m[2] {
			if isHanRune(r) {
				han++
				if !strings.ContainsRune(body, r) {
					missing++
				}
			}
		}
		if 2*missing > han {
			continue
		}
		kept = append(kept, raw)
	}
	return strings.Join(kept, "\n")
}

// hokkienSourceRoma:台语歌留得住的那份源读音 —— 去掉说明行;一行带时间的读音都不剩、或者是普通话拼音时为空。
func hokkienSourceRoma(lyrics, roma string) string {
	if roma == "" {
		return ""
	}
	roma = dropRomaNoteLines(lyrics, roma)
	if !isTimedLRC(roma) || romaLooksMandarinForHokkien(lyrics, roma) {
		return ""
	}
	return roma
}

// borrowHokkienRoma:同一轮里按名次第一份能用在 lyrics 上的台语读音:过了身份关的候选自带的、留得住的(hokkienSourceRoma);
// 正文跟 lyrics 一字不差就整份用,否则按行对齐搬过来(borrowedTranslation,同借译文的够数规则)。借不到为空。
func borrowHokkienRoma(lyrics string, scored []scoredLyricCandidateResult) string {
	for _, c := range scored {
		if c.Score < 0 || c.Lyrics == "" || c.LyricsRoma == "" || (c.Lyrics != lyrics && !c.lendable()) {
			continue
		}
		roma := hokkienSourceRoma(c.Lyrics, c.LyricsRoma)
		if roma == "" {
			continue
		}
		if c.Lyrics == lyrics {
			return roma
		}
		if moved, ok := borrowedTranslation(lyrics, c.Lyrics, roma); ok {
			return moved
		}
	}
	return ""
}

// gainHokkienRoma:台语歌没有读音、或只有引擎标的台罗时,向这一轮的候选借一份歌词源的(borrowHokkienRoma)。
// 用户手改过的歌词不动。
func (e *enrichEntry) gainHokkienRoma(scored []scoredLyricCandidateResult) {
	if e.SongLanguage != songLanguageHokkien || e.Lyrics.IsZero() || !e.hokkienRomaReplaceable() || e.lyricsHandEdited() {
		return
	}
	if roma := borrowHokkienRoma(e.Lyrics.String(), scored); roma != "" {
		e.LyricsRoma = bt(roma)
	}
}

// candidateSongLanguage:这条候选单看自己是哪种语言的歌(entrySongLanguage 按它自己当冠军算)。
func candidateSongLanguage(c scoredLyricCandidateResult, scored []scoredLyricCandidateResult) string {
	if c.Lyrics == "" {
		return ""
	}
	return entrySongLanguage(c.Source, c.Lyrics, c.LyricsRoma, scored)
}

// withCandidateSongLanguage:给「搜索候选歌词」的每条候选标上语种(SongLanguage),台语候选的读音换成留得住的那份
// (hokkienSourceRoma),跟选它之后写进条目的一样;留不下读音的台语候选另带一份引擎标的台罗(LyricsRomaGenerated),
// 预览用,「自带读音」不算它。返回新切片,不改 results。
func withCandidateSongLanguage(results []scoredLyricCandidateResult) []scoredLyricCandidateResult {
	out := make([]scoredLyricCandidateResult, len(results))
	for i, c := range results {
		c.SongLanguage = candidateSongLanguage(c, results)
		if c.SongLanguage == songLanguageHokkien {
			c.LyricsRoma = hokkienSourceRoma(c.Lyrics, c.LyricsRoma)
			if c.LyricsRoma == "" {
				c.LyricsRomaGenerated = tailoLRC(c.Lyrics)
			}
		}
		out[i] = c
	}
	return out
}

// chineseDialectLyrics:原文是台语或粤语(按正文判)。这两种歌的普通话译文对用户有用,「原文已经是中文、不要中文译文」那道闸
// 不拦它们。只用在借译文、补译文上,不进打分(usableValueAdd 不改)。
func chineseDialectLyrics(lyrics string) bool {
	return lyricsLookHokkien(lyrics) || lyricsLookCantonese(lyrics)
}

// usableTranslationForEntry:这份译文能不能写进条目。同 usableValueAdd 的译文判据,只是台语、粤语原文不受「原文已经是中文」
// 那道闸拦:语言对得上、带时间、行数够就收。
func usableTranslationForEntry(lyrics, tr, trLang, targetLang string) bool {
	if ok, _ := usableValueAdd(lyrics, tr, trLang, "", targetLang); ok {
		return true
	}
	if tr == "" || !chineseDialectLyrics(lyrics) {
		return false
	}
	lang, target := primaryLangTag(trLang), primaryLangTag(targetLang)
	return lang != "" && lang == target && isTimedLRC(tr) && 2*timedNonEmptyLRCLines(tr) >= timedNonEmptyLRCLines(lyrics)
}

// primaryLangTag:语言标签的主语言子标签,小写(zh-Hant、zh_hans、zh 都是 zh)。
func primaryLangTag(s string) string {
	if i := strings.IndexAny(s, "-_"); i >= 0 {
		s = s[:i]
	}
	return strings.ToLower(strings.TrimSpace(s))
}

// ---- 存量台语歌播放到时补问一次读音 ----

// hokkienRomaBackfillTried:这一进程里补问过的 key → 当时正文的指纹。调用方持 enrichMu。
var hokkienRomaBackfillTried = map[string]string{}

// hokkienRomaBackfillSearch 是补问实际调用的搜索;测试换成假实现。
var hokkienRomaBackfillSearch = func(ctx context.Context, artist, title, album string, durationSecs float64) []scoredLyricCandidateResult {
	_, scored := scoredLyricCandidates(ctx, artist, title, album, durationSecs)
	return scored
}

// enabledHokkienRomaSources:开着的、编在核心里的、算一整家、会带读音的联网源。
func enabledHokkienRomaSources() []string {
	r := lyricProviders()
	var out []string
	for _, s := range r.networkNames {
		d := r.descriptor(s)
		if d != nil && d.Origin == originBuiltin && d.Assembly != nil && d.Assembly.Reads.has(fieldRomanization) &&
			r.wholeSource(s) && r.sourceEnabled(s) {
			out = append(out, s)
		}
	}
	return out
}

// needsHokkienRomaBackfill:台语歌、有词、没有歌词源的读音(hokkienRomaReplaceable)、用户没手改过,而且有能问的源。
func needsHokkienRomaBackfill(e enrichEntry) bool {
	return e.SongLanguage == songLanguageHokkien && !e.Instrumental && !e.Lyrics.IsZero() && !e.lyricsHandEdited() &&
		len(enabledHokkienRomaSources()) > 0 && e.hokkienRomaReplaceable()
}

// hokkienRomaReplaceable:读音是空的,或者就是引擎按这份正文标的台罗(跟现在 tailoLRC 生成的一字不差)。歌词源的读音
// 到了就换掉它。不另记「是生成的」标记:拷条目、同曲同步的各条路径不用跟着带。
func (e enrichEntry) hokkienRomaReplaceable() bool {
	return e.LyricsRoma.IsZero() || (!e.Lyrics.IsZero() && e.LyricsRoma.EqualString(tailoLRCMemo(e.Lyrics.String())))
}

// hokkienRomaBackfillOnce:这一进程里这个 key 在这份正文下第一次问到时返回 true。调用方持 enrichMu。
func hokkienRomaBackfillOnce(key string, e enrichEntry) bool {
	fp := kanaRomaFingerprint("", e.Lyrics.String(), "")
	if prev, ok := hokkienRomaBackfillTried[key]; ok && prev == fp {
		return false
	}
	hokkienRomaBackfillTried[key] = fp
	return true
}

// backfillHokkienRoma:只问 enabledHokkienRomaSources 搜一轮,跟正常解析同一套打分过身份关,借到读音就存。不重新选源、
// 不动正文。base 带着用户存的检索曲名(withLyricSearchTitle)。调用方已置 enrichInflight[key]。
func backfillHokkienRoma(base context.Context, key, artist, title, album string, durationSecs float64) {
	defer func() {
		enrichMu.Lock()
		delete(enrichInflight, key)
		enrichMu.Unlock()
	}()
	enrichMu.Lock()
	e, ok := enrichCache[key]
	enrichMu.Unlock()
	if !ok || !needsHokkienRomaBackfill(e) {
		return
	}
	sources := enabledHokkienRomaSources()
	ctx, cancel := withCancelAfter(withLyricSourceOnly(withBackgroundOutbound(base), sources), lyricSearchDeadline)
	scored := hokkienRomaBackfillSearch(ctx, artist, title, album, durationSecs)
	cancel()
	roma := borrowHokkienRoma(e.Lyrics.String(), scored)
	log.Printf("hokkien roma backfill: %s  sources=%v candidates=%d borrowed=%t", key, sources, len(scored), roma != "")
	if roma == "" {
		return
	}
	enrichMu.Lock()
	cur, ok := enrichCache[key]
	// 补问这段时间里正文或读音被别的路径改过,这一份不再对应它。
	if !ok || !cur.Lyrics.Equal(e.Lyrics) || !cur.LyricsRoma.Equal(e.LyricsRoma) || cur.SongLanguage != songLanguageHokkien || cur.lyricsHandEdited() {
		enrichMu.Unlock()
		return
	}
	cur.LyricsRoma = bt(roma)
	enrichCache[key] = cur
	enrichDirty = true
	// 必须先解锁:requestEnrichSaveFor 可能当场保存,保存要取 enrichMu。
	enrichMu.Unlock()
	requestEnrichSaveFor(key)
	exportLyricsFilesFor(key)
}
