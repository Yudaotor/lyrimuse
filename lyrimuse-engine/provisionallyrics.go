package main

import (
	"context"
	"log"
	"log/slog"
	"math"
	"slices"
	"strconv"
	"strings"
	"sync"
	"unicode/utf8"
)

// 首轮先上屏:scoredLyricCandidatesStreaming 首轮检索完、接着要跑补查轮(别名 / 主唱变体 / 标题反查)
// 之前,把首轮结果交给 ctx 上挂的回调一次。首次解析拿它先提交一份歌词,补查轮跑完后最终结果整条覆盖。
// 补查轮要先联网找别名、再逐个别名重查,首轮之后常常还要几秒到十几秒;首轮已经挑得出歌词时,
// 不让显示等这几秒。见 09 章决策 102。
//
// 首轮一个可用候选都没有时不回调,也不消耗这一次:救急轮(标题拆分 / 翻唱者 / 别名救急)
// 进到递归调用里拿到结果时,由递归那一层的补查轮入口回调。
//
// 正在播的这首还可能在首轮中途就先上屏一次(showEarly,见 earlylyrics.go)。那样的话首轮收齐时
// 只有该换掉先上屏的那份(keepShownLyrics)、或者那份自己多了东西时才再回调,同一个 ctx 上合计至多两次。
type provisionalLyricsKey struct{}

type provisionalLyricsHook struct {
	mu    sync.Mutex
	fired bool
	// early:首轮中途已经先上屏过,shown 是那一份;rechecked:首轮收齐后已经比过一次。
	early, rechecked bool
	shown            scoredLyricCandidateResult
	fn               func(neteaseInfo, []scoredLyricCandidateResult)
}

// withProvisionalLyrics 挂回调。fn 在检索 goroutine 里同步执行,只该做提交这种快操作。
func withProvisionalLyrics(ctx context.Context, fn func(neteaseInfo, []scoredLyricCandidateResult)) context.Context {
	return context.WithValue(ctx, provisionalLyricsKey{}, &provisionalLyricsHook{fn: fn})
}

// showEarly 由 earlyLyricsWatch 在首轮中途调用:同一个 ctx 上至多一次,而且只在还没有回调过时。picked 是 results 挑出来的那份。
func (h *provisionalLyricsHook) showEarly(ctx context.Context, ne neteaseInfo, results []scoredLyricCandidateResult,
	picked *scoredLyricCandidateResult) bool {
	if ctx.Err() != nil || picked == nil {
		return false
	}
	h.mu.Lock()
	if h.fired {
		h.mu.Unlock()
		return false
	}
	h.fired, h.early = true, true
	h.shown = *picked
	h.mu.Unlock()
	h.fn(ne, results)
	return true
}

// notifyProvisionalLyrics 在每个补查轮的入口调用。没先上屏过时至多回调一次;首轮中途先上屏过时,
// 第一次调用按最终定案同一套判据(keepShownLyrics)定用哪份,定下来的那份上屏后跟先上屏的看得出不同(sameShownLyrics)
// 才回调,之后不再回调。见 09 章决策 203、559。
func notifyProvisionalLyrics(ctx context.Context, ne neteaseInfo, results []scoredLyricCandidateResult) {
	h, _ := ctx.Value(provisionalLyricsKey{}).(*provisionalLyricsHook)
	if h == nil || ctx.Err() != nil || !hasUsableLyricCandidate(results) {
		return
	}
	h.mu.Lock()
	switch {
	case !h.fired:
		h.fired = true
	case h.early && !h.rechecked:
		h.rechecked = true
		if p := keepShownLyrics(results, pickLyricCandidate(results), &h.shown); p == nil || sameShownLyrics(*p, h.shown) {
			h.mu.Unlock()
			return
		}
	default:
		h.mu.Unlock()
		return
	}
	h.mu.Unlock()
	h.fn(ne, results)
}

// neteasePeripheralFields 网易云这一趟带回的外围字段(封面、单曲链接)和曲长。
func neteasePeripheralFields(ne neteaseInfo, durationSecs float64) enrichEntry {
	var e enrichEntry
	e.CoverURL = ne.Cover
	if e.CoverURL != "" {
		e.CoverSource = "netease"
		e.CoverAlbum = ne.Album
	}
	e.NeteaseURL = ne.SongURL
	e.DurationSecs = durationSecs
	return e
}

// lyricsEntryFromScored 按一轮检索结果拼出条目里歌词那部分:网易云封面与链接、各源到场情况、决策存档、
// 选中的歌词。首次解析的最终结果和首轮先上屏的那一份都走这里,两份字段口径一致。选不出歌词时 picked 为 nil,
// 纯音乐 / 纯文本兜底由调用方处理。
//
// 决策日志一首只记一行:provisional(先上屏那一份)落 Debug,它跟最终定案通常一模一样;最终定案时
// shownFirst 是先上屏那份的源("" = 没有先上屏),跟最终胜者不同就带上 provisional_winner,开头几秒
// 显示的是另一份歌词这件事照样看得到。
//
// onScreen 是最近一次提交上屏的那一份(nil = 没有)。挑出来的是别的源、换过去却没有好处时,留在屏上那个源
// (keepShownLyrics),日志带 kept_on_screen_over。首轮收齐后的补提交和最终定案都这样判。
func lyricsEntryFromScored(decisionPath, key, artist, title, album string, durationSecs float64, ne neteaseInfo,
	scored []scoredLyricCandidateResult, skipped []string, queries []lyricQueryRecord,
	provisional bool, shownFirst string, onScreen *scoredLyricCandidateResult) (enrichEntry, *scoredLyricCandidateResult) {
	e := neteasePeripheralFields(ne, durationSecs)
	// 不管选没选中,都记下这一轮到底有哪些源真的给出了可用候选 —— needsLyricsRetry
	// 靠"有启用的源这轮没露面"来判断这次结果是不是在信息不全的情况下做的决定。
	e.LyricsSourcesSeen = lyricSourcesWithCandidates(scored)
	e.LyricsSourcesResponded = lyricSourcesResponded(scored)
	e.LyricsSourcesSkipped = lyricSourcesSkippedForRetry(skipped)
	e.LyricsSongwriters = songwritersFromScored(scored)
	picked := pickLyricCandidate(scored)
	var extra []any
	if kept := keepShownLyrics(scored, picked, onScreen); kept != picked {
		extra = append(extra, "kept_on_screen_over", picked.Source)
		picked = kept
	}
	e.LyricsDecision = newLyricsDecision(
		decisionPath, key, artist, title, album, durationSecs, scored, picked, picked != nil)
	if !provisional && shownFirst != "" && (picked == nil || picked.Source != shownFirst) {
		extra = append(extra, "provisional_winner", shownFirst)
	}
	logLyricsDecision(e.LyricsDecision, picked, provisional, extra...)
	e.LyricsDecision.SourcesSkipped = skipped
	e.LyricsDecision.QueriesTried = queries
	if picked == nil {
		return e, nil
	}
	// 选中了 → 这一轮就是当前歌词的出处(分槽语义见 LyricsDecisionApplied)。
	e.LyricsDecisionApplied = e.LyricsDecision
	e.Lyrics = bt(picked.Lyrics)
	e.LyricsSource, e.LyricsSourceURL, e.LyricsOrigin = picked.Source, picked.SourceURL, lyricsOriginOf(picked.OnDevice)
	e.LyricsRefetch = picked.Refetch
	e.LyricsCredit = picked.Credit
	e.LyricsScore = picked.Score
	e.stampLyricsScoring()
	e.ResolvedDurationSecs = durationSecs
	e.LyricsTr, e.LyricsRoma, e.LyricsYRC = bt(picked.LyricsTr), bt(picked.LyricsRoma), bt(picked.LyricsYRC)
	e.LyricsBG, e.LyricsBGChecked = bt(picked.LyricsBG), lyricsBGParserVersion
	refreshKana(&e, scored)
	e.settleLRCLIBWordLookup(scored)
	e.SongLanguage = entrySongLanguage(picked.Source, picked.Lyrics, picked.LyricsRoma, scored)
	e.dropHokkienRoma()
	e.gainHokkienRoma(scored)
	e.dropUnusableCantoneseRoma()
	// 这里只做粤拼、台罗(纯查表)。helper 那一步要起子进程,排在出词之后由 resolveTrackEnrichment 补。
	e.maybeGenerateLookupRoma()
	// 译文换人了,描述译文的两个字段必须跟着换:语言(否则拿旧语言判新译文),
	// 来源(否则上一轮机翻留下的 "machine" 会让新来的社区译文被标成机翻)。
	e.LyricsTrLang, e.LyricsTrSource = picked.LyricsTrLang, lyricsTrSourceFor(picked)
	return e, picked
}

// earlyCommitLog 给「歌词先上屏」那个回调记日志。首轮先上屏(首轮中途或收齐时)也走同一个回调,一首歌回调一到三次、
// 多半是同一份:第一次、或来源换了的那一次落 Info,同一来源的落 Debug。回调可能来自检索的并发协程,加锁。
type earlyCommitLog struct {
	mu     sync.Mutex
	source string
}

func (l *earlyCommitLog) note(key, source string) {
	l.mu.Lock()
	prev := l.source
	l.source = source
	l.mu.Unlock()
	switch {
	case prev == "":
		log.Printf("lyrics: committed early for %q (source=%s), peripheral fields still resolving", key, source)
	case prev != source:
		log.Printf("lyrics: committed early for %q (source=%s, replacing the first-round %s), peripheral fields still resolving",
			key, source, prev)
	default:
		slog.Debug("lyrics: committed early again, same source", "key", key, "source", source)
	}
}

// keepShownLyrics:picked 是另一个源、换过去却没有好处时,换成 scored 里 onScreen 那个源的那一条;找不到就照旧用 picked。
// 没有好处分两种:上屏后跟 onScreen 看不出差别(sameShownLyrics);或者屏上那份在这一轮里(正文、逐字、背景人声没变)跟
// picked 分数接近、内容和时间轴对得上、不缺东西(closeShownLyrics)。见 09 章决策 203、559。
func keepShownLyrics(scored []scoredLyricCandidateResult, picked, onScreen *scoredLyricCandidateResult) *scoredLyricCandidateResult {
	if picked == nil || onScreen == nil || picked.Source == onScreen.Source {
		return picked
	}
	// 屏上那份是不算一整家的来源(wholeSource)交的、挑中的算一整家:同一份歌词记在挑中的那个来源头上。
	if reg := lyricProviders(); reg.wholeSource(picked.Source) && !reg.wholeSource(onScreen.Source) {
		return picked
	}
	usable := lyricCandidateUsable(scored)
	same := sameShownLyrics(*picked, *onScreen)
	for i := range scored {
		c := &scored[i]
		if c.Source != onScreen.Source || !usable(*c) {
			continue
		}
		if same && sameShownLyrics(*c, *onScreen) || sameShownBody(*c, *onScreen) && closeShownLyrics(*c, *picked) {
			return c
		}
	}
	return picked
}

// 屏上那份跟胜者算不算分不出高下(closeShownLyrics)的门槛。
const (
	// closeShownMaxOffsetMs:两份整首显示轴的中位差上限。
	closeShownMaxOffsetMs = 300
	// closeShownMinBodyShare:屏上那份的正文字数不到胜者的这个比例就算少了词。各家认不出的署名、语气词会差出几个百分点。
	closeShownMinBodyShare = 0.9
	// closeShownMinPartShare:屏上那份的逐字 / 译文 / 罗马音 / 背景人声盖住正文行的比例,不到胜者那个比例的这么多就算缺。
	closeShownMinPartShare = 0.95
)

// closeShownLyrics:屏上那份 shown 跟这一轮的胜者 picked 分不出高下,换过去没有好处:胜者高不到 lyricsUpgradeMinGain 分;
// 两份正文互证(同打分的门槛);整首显示轴对得上(中位差不超过 closeShownMaxOffsetMs,结尾也对得上);屏上那份不缺胜者有的
// 东西(shownLyricsLacks)。两份的分要是同一轮打的。「顺序优先」不比分,一律不算;开着「优先用歌曲文件自带的歌词」时,
// 胜者是文件自带的、屏上那份不是也不算。见 09 章决策 559。
func closeShownLyrics(shown, picked scoredLyricCandidateResult) bool {
	f := features()
	if f.LyricsSourceMode == lyricsModePriority ||
		f.PreferLocalFileLyrics && lyricSourceIsFileLyrics(picked.Source) && !lyricSourceIsFileLyrics(shown.Source) ||
		picked.Score-shown.Score >= lyricsUpgradeMinGain || shownLyricsLacks(shown, picked) {
		return false
	}
	offset, ok := durationTieOffsetMs(displayedTimeline(shown.Lyrics, shown.LyricsYRC), displayedTimeline(picked.Lyrics, picked.LyricsYRC))
	return ok && offset <= closeShownMaxOffsetMs && -offset <= closeShownMaxOffsetMs &&
		lyricsEndTogether(shown.Lyrics, picked.Lyrics) &&
		lyricBodySimilarity(lyricConsensusBody(shown.Lyrics), lyricConsensusBody(picked.Lyrics)) >= lyricConsensusSimThreshold
}

// lyricsEndTogether:两份 LRC 的末句时刻相差不超过 durationTieWindowMs,或者唱到同一句结束(durationTieSameEnding)。
func lyricsEndTogether(a, b string) bool {
	x, okA := lastLRCTimestampSecs(a)
	y, okB := lastLRCTimestampSecs(b)
	if okA && okB && math.Abs(x-y)*1000 <= durationTieWindowMs {
		return true
	}
	return durationTieSameEnding(timelineLines(a, 0, lyricSpeakerLabels(a)), timelineLines(b, 0, lyricSpeakerLabels(b)))
}

// shownLyricsLacks:屏上那份 shown 缺不缺胜者 picked 有的东西。正文按字数比(closeShownMinBodyShare);逐字、译文、罗马音、背景人声
// 按盖住自己多少正文行比(closeShownMinPartShare),两家分行不同也能比,署名行不算正文行;译文语言不同也算缺。
func shownLyricsLacks(shown, picked scoredLyricCandidateResult) bool {
	runes := func(c scoredLyricCandidateResult) int { return utf8.RuneCountInString(lyricConsensusBody(c.Lyrics)) }
	if float64(runes(shown)) < closeShownMinBodyShare*float64(runes(picked)) {
		return true
	}
	shownLines, pickedLines := len(borrowLRCLines(shown.Lyrics)), len(borrowLRCLines(picked.Lyrics))
	fewer := func(shownN, pickedN int) bool {
		share := func(n, lines int) float64 { return min(1, float64(n)/float64(max(1, lines))) }
		return share(shownN, shownLines) < closeShownMinPartShare*share(pickedN, pickedLines)
	}
	return fewer(len(yrcLineHeads(shown.LyricsYRC)), len(yrcLineHeads(picked.LyricsYRC))) ||
		fewer(len(yrcLineHeads(shown.LyricsBG)), len(yrcLineHeads(picked.LyricsBG))) ||
		fewer(timedNonEmptyLRCLines(shown.LyricsTr), timedNonEmptyLRCLines(picked.LyricsTr)) ||
		fewer(timedNonEmptyLRCLines(shown.LyricsRoma), timedNonEmptyLRCLines(picked.LyricsRoma)) ||
		picked.LyricsTr != "" && primaryLangTag(shown.LyricsTrLang) != primaryLangTag(picked.LyricsTrLang)
}

// sameShownLyrics:两份候选上屏后看不看得出差别。整行正文、逐字、译文、罗马音、背景人声逐一按 shownLyricsForm 比,
// 任何一处不同(时间差 1 毫秒也算)都是不同。
func sameShownLyrics(a, b scoredLyricCandidateResult) bool {
	return sameShownBody(a, b) &&
		slices.Equal(shownLyricsForm(a.LyricsTr), shownLyricsForm(b.LyricsTr)) &&
		slices.Equal(shownLyricsForm(a.LyricsRoma), shownLyricsForm(b.LyricsRoma))
}

// sameShownBody:同 sameShownLyrics,只比整行正文、逐字和背景人声。译文、罗马音会在后面几轮里补上或借到,不影响这是不是同一份。
func sameShownBody(a, b scoredLyricCandidateResult) bool {
	return slices.Equal(shownLyricsForm(a.Lyrics), shownLyricsForm(b.Lyrics)) &&
		slices.Equal(shownLyricsForm(a.LyricsYRC), shownLyricsForm(b.LyricsYRC)) &&
		slices.Equal(shownLyricsForm(a.LyricsBG), shownLyricsForm(b.LyricsBG))
}

// lyricsCandidateAddsNothingShown:把条目现存这份换成候选 c,屏上看不出多了或改了什么 —— 整行正文与时间轴上屏后一样
// (shownLyricsForm 的口径);逐字、译文、罗马音、背景人声这几份,c 要么没给、要么跟现存那份一样。现存那份多出来的
// (机翻补的译文、引擎生成的罗马音、c 没给的逐字)不算差别:不换就不会丢。
func lyricsCandidateAddsNothingShown(e enrichEntry, c scoredLyricCandidateResult) bool {
	if e.Lyrics.IsZero() || !slices.Equal(shownLyricsForm(e.Lyrics.String()), shownLyricsForm(c.Lyrics)) {
		return false
	}
	covered := func(current, candidate string) bool {
		return candidate == "" || slices.Equal(shownLyricsForm(current), shownLyricsForm(candidate))
	}
	return covered(e.LyricsYRC.String(), c.LyricsYRC) && covered(e.LyricsTr.String(), c.LyricsTr) &&
		covered(e.LyricsRoma.String(), c.LyricsRoma) && covered(e.LyricsBG.String(), c.LyricsBG)
}

// keepsShownLyricsOver:重评、升级重试的冠军跟条目现存这份原文不同,换上去却没有好处时留着现存这份:屏上看不出差别
// (lyricsCandidateAddsNothingShown),或者现存这份也在这一轮候选 scored 里、跟冠军分不出高下(entryCloseToPicked)。
// 原文相同的不归这里管(补逐字、换源记账照旧)。见 09 章决策 203、559。
func keepsShownLyricsOver(e enrichEntry, scored []scoredLyricCandidateResult, picked *scoredLyricCandidateResult) bool {
	return picked != nil && !e.Lyrics.EqualString(picked.Lyrics) &&
		(lyricsCandidateAddsNothingShown(e, *picked) || entryCloseToPicked(e, scored, *picked))
}

// entryCloseToPicked:条目现存这份按这一轮的分(currentLyricsRoundScore)跟冠军比,是不是分不出高下(closeShownLyrics,跟先上屏
// 之后留不留同一个判据)。这一轮没有它同源同文的候选时没有同一轮的分,不算。机翻的译文不算现存这份有译文。
func entryCloseToPicked(e enrichEntry, scored []scoredLyricCandidateResult, picked scoredLyricCandidateResult) bool {
	score, _, ok := currentLyricsRoundScore(e, scored, true)
	if !ok || e.Lyrics.IsZero() {
		return false
	}
	current := scoredLyricCandidateResult{Source: e.LyricsSource, Score: score, Lyrics: e.Lyrics.String(), LyricsYRC: e.LyricsYRC.String(),
		LyricsBG: e.LyricsBG.String(), LyricsRoma: e.LyricsRoma.String()}
	if e.LyricsTrSource != lyricsTrSourceMachine {
		current.LyricsTr, current.LyricsTrLang = e.LyricsTr.String(), e.LyricsTrLang
	}
	return closeShownLyrics(current, picked)
}

// shownLyricsForm 把一份歌词换成只留上屏看得出的部分:LRC 行的时间标签换算成毫秒(`[00:01.5]` 与 `[00:01.500]` 相同),
// 逐字行(`[1000,500]…`)原样;[offset:] 不为 0 时单记一项;元信息行(`[ti:]`、`[id:]`)、不带时间的行、行首尾空白都不算。
func shownLyricsForm(s string) []string {
	var out []string
	if off := lrcOffsetTagMs(s); off != 0 {
		out = append(out, "offset:"+strconv.Itoa(off))
	}
	for _, raw := range strings.Split(s, "\n") {
		line := strings.TrimSpace(raw)
		if m := lrcLinePattern.FindStringSubmatch(line); m != nil {
			var b strings.Builder
			for _, tag := range lrcTimeTagPattern.FindAllString(m[1], -1) {
				if st := lrcTimestampCaptureRe.FindStringSubmatch(tag); st != nil {
					b.WriteString("[" + strconv.Itoa(lrcStampMs(st)) + "]")
				} else {
					b.WriteString(tag)
				}
			}
			out = append(out, b.String()+strings.TrimSpace(m[2]))
		} else if len(line) > 1 && line[0] == '[' && line[1] >= '0' && line[1] <= '9' {
			out = append(out, line)
		}
	}
	return out
}
