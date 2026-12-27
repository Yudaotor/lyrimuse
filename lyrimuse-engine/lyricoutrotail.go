package main

import (
	"regexp"
	"slices"
	"strings"
	"unicode"
)

// 别家只多写了尾声时,末句早的候选不按「时长对不上」扣。判据与全库回放见 09 章决策 560。
//
// corroboratedEndings、contentConsensusPeers 的规矩是:批里只要有一条候选末句跟曲长吻合,末句早一大截的就都扣
// durationOff、领不到共识分,防几家一起抓错版本。可是末句跟得上曲长的那家常常只是把结尾的哼唱、署名写了进去,别家的词一句没少。
// markOutroOnlyShort 把这种候选标出来(lyricCandidate.outroOnlyShort),打分时不扣、共识分照领。要同时满足:
//   - 末句比曲长早到 durationFits 不认,源自报的曲长跟本地差不超过 timelineAnchorDurationToleranceSecs;
//   - 有一家末句跟曲长吻合的(outroReference)跟它整首显示轴对齐,到它末句为止的正文互证(lyricConsensusSimThreshold);
//   - 每一家跟它对齐的,在它末句之后多出来的词不超过 outroMaxNewLines 行,连唱过的一起不超过 outroMaxExtraLines 行
//     (outroExtraLines);
//   - 末句跟曲长吻合的几家里,没有跟它对齐、自己就带逐字的(那份既完整又有逐字,用不着放短的这份),也没有自报曲长同样对得上、
//     时间轴却跟它整体平移的(哪一份对得上本地判不了)。
const (
	outroMaxNewLines   = 3
	outroMaxExtraLines = 5
	// outroCreditTableLines:末句之后至少这么多行是「中文职务 英文职务 by 人名」,从第一行起往后都当职员表。
	outroCreditTableLines = 3
)

// outroReference:c 能不能拿来比「别家在末句之后多写了什么」:算一整家的来源、带时间轴、不是只有署名,末句跟曲长吻合,
// 自报曲长没说自己是另一段录音。
func outroReference(reg *lyricProviderRegistry, c lyricCandidate, durationSecs float64) bool {
	if !reg.wholeSource(c.source) || c.plainTextOnly || !isTimedLRC(c.lyrics) || isCreditOnlyLRC(c.lyrics) ||
		sourceReportsAnotherRecording(c.sourceReportedDurationSecs, durationSecs) {
		return false
	}
	last, ok := lastLRCTimestampSecs(c.lyrics)
	return ok && durationFits(last, durationSecs)
}

// outroShortCandidate:c 的末句比曲长早到 durationFits 不认,而源自报的曲长就是本地这一段。
func outroShortCandidate(c lyricCandidate, durationSecs float64) bool {
	if c.plainTextOnly || !withinAnchorDuration(c.sourceReportedDurationSecs, durationSecs) || !isTimedLRC(c.lyrics) {
		return false
	}
	last, ok := lastLRCTimestampSecs(c.lyrics)
	return ok && last < durationSecs && !durationFits(last, durationSecs)
}

// markOutroOnlyShort 给整批候选填上 outroOnlyShort。两条流水线(rankLyricSourceResultsWith、mergeLyricCandidateRounds)都要在
// contentConsensusPeers 和打分之前调它:这两步都读这个标记。
func markOutroOnlyShort(reg *lyricProviderRegistry, candidates []lyricCandidate, durationSecs float64) {
	var refs, short []int
	for i := range candidates {
		candidates[i].outroOnlyShort = false
		if durationSecs <= 0 {
			continue
		}
		if outroReference(reg, candidates[i], durationSecs) {
			refs = append(refs, i)
		} else if outroShortCandidate(candidates[i], durationSecs) {
			short = append(short, i)
		}
	}
	if len(refs) == 0 || len(short) == 0 {
		return
	}
	lines := make(map[int][]timelineLine, len(refs))
	for _, r := range refs {
		lines[r] = displayedTimeline(candidates[r].lyrics, candidates[r].wordTimingYRC)
	}
	for _, s := range short {
		c := &candidates[s]
		own := displayedTimeline(c.lyrics, c.wordTimingYRC)
		if len(own) == 0 {
			continue
		}
		c.outroOnlyShort = outroOnly(own, candidates, refs, lines, durationSecs)
	}
}

// outroOnly:显示轴是 own 的那份候选跟 refs 里末句跟曲长吻合的几家比,是不是只少了尾声(条件见文件头注)。
func outroOnly(own []timelineLine, candidates []lyricCandidate, refs []int, lines map[int][]timelineLine, durationSecs float64) bool {
	backed := false
	for _, r := range refs {
		ref := candidates[r]
		rel, offset := classifyTimelinesShift(own, lines[r], timelineAnchorConflictMs)
		switch rel {
		case timelineAligned:
			if ref.hasWordTiming {
				return false
			}
			tail := outroExtraLines(ref.lyrics, own, offset)
			if tail.fresh > outroMaxNewLines || tail.fresh+tail.repeated > outroMaxExtraLines {
				return false
			}
			backed = backed || lyricBodySimilarity(timelineText(own), tail.before) >= lyricConsensusSimThreshold
		case timelineShiftedLater, timelineShiftedEarlier:
			if withinAnchorDuration(ref.sourceReportedDurationSecs, durationSecs) {
				return false
			}
		}
	}
	return backed
}

// timelineText:一条显示轴的正文连起来。
func timelineText(lines []timelineLine) string {
	var b strings.Builder
	for _, l := range lines {
		b.WriteString(l.norm)
	}
	return b.String()
}

// outroTail:一份歌词跟末句早的那份比。before 是到那份末句为止的正文;之后多写的词里,fresh 行没唱过,repeated 行前面唱过。
type outroTail struct {
	before          string
	fresh, repeated int
}

// outroExtraLines 数 full 在 short 的末句之后多写了几行词。整行都是哼唱(outroVocable)、署名、段落标记的不算。offsetMs 是 short
// 减 full 的中位时差。
func outroExtraLines(full string, short []timelineLine, offsetMs int) outroTail {
	speakers := lyricSpeakerLabels(full)
	end := short[len(short)-1].ms - offsetMs + timelineNearMs
	type tailLine struct {
		ms         int
		text, norm string
	}
	var before, after []tailLine
	off := lrcOffsetTagMs(full)
	for _, line := range strings.Split(full, "\n") {
		stamps := lrcTimestampCaptureRe.FindAllStringSubmatch(line, -1)
		if len(stamps) == 0 {
			continue
		}
		text := timelineBodyText(strings.TrimSpace(replaceLRCTimestamps(line, "")), speakers)
		norm := normTimelineText(text)
		if norm == "" {
			continue
		}
		for _, s := range stamps {
			l := tailLine{lrcStampMs(s) - off, text, norm}
			if l.ms <= end {
				before = append(before, l)
			} else {
				after = append(after, l)
			}
		}
	}
	byTime := func(a, b tailLine) int { return a.ms - b.ms }
	slices.SortStableFunc(before, byTime)
	slices.SortStableFunc(after, byTime)
	credits, first := 0, len(after)
	for i, l := range after {
		if bilingualCreditByRe.MatchString(l.text) {
			credits++
			first = min(first, i)
		}
	}
	if credits >= outroCreditTableLines {
		after = after[:first]
	}
	var sung strings.Builder
	for _, l := range before {
		sung.WriteString(l.norm)
	}
	t := outroTail{before: sung.String()}
	heard := t.before + timelineText(short)
	for _, l := range after {
		switch {
		case isLyricMarkerLine(l.text) || bilingualCreditByRe.MatchString(l.text) || outroVocable(l.text):
			continue
		case strings.Contains(heard, l.norm):
			t.repeated++
		default:
			t.fresh++
		}
		heard += l.norm
	}
	return t
}

// bilingualCreditByRe:没有冒号的职员表行「中文职务 英文职务 by 人名」(「混音工程师 Mixed by 某某」「鼓 Drums by 某某」)。
// 「陪着你 stand by me」长得一样,所以只拿来数末句之后的行,别进「哪几行算正文」的公用判据。
var bilingualCreditByRe = regexp.MustCompile(`(?i)^\p{Han}{1,12}[\s\x{3000}]*[a-z][a-z&/\s]*[\s\x{3000}]by[\s\x{3000}]+\S`)

// outroVocable:整行只有哼唱、语气词(「La la la」「Oh, yeah」「啦啦啦」「ラララ」)。逐个词认,有一个词不是就不算。
func outroVocable(text string) bool {
	words := strings.FieldsFunc(strings.ToLower(foldDiacritics(foldFullwidthAlnum(text))), func(r rune) bool {
		return !unicode.IsLetter(r) && !unicode.IsDigit(r) && !unicode.IsMark(r)
	})
	return len(words) > 0 && !slices.ContainsFunc(words, func(w string) bool { return !outroVocableRe.MatchString(w) })
}

// outroVocableRe:一个哼唱词。拉丁字母的按音节列,别写成「任意几个元音」:「you」「away」「I」都是词。假名、谚文单字也可能是词,
// 「ラ」「ナ」「나」「на」要叠两次以上。
var outroVocableRe = regexp.MustCompile(`^(?:` + strings.Join([]string{
	`(?:la+h?|na+h?|da+h?|ba+h?|ha+h?|pa+|ra+h?|sha+|du+h?|doo+|dum|bum|dam|di)+`,
	`(?:o+h+)+|o{2,}|a+h+|a{2,}|u+h+|e+h+|m{2,}|h+m+|(?:mm+h+m*)+|uh+huh|huh`,
	`y+e+a+h*|ye+h+|ya+h+|yo+|yup|yep|yay|ay+e?|ey+|he+y+|hi+ya|hoo+|ho+|hu+|wo+a+h*|who+a+h*|wo+w*|woo+h*|ow+|oi|aw+|ugh+`,
	`[啦啊哦噢喔呜嗚嗯唔欸诶誒嘿嗨耶呀哟喲哈吼呼哇咿嘟哒噜嚕喂]+`,
	`(?:ら[ーっ]*){2,}|(?:ラ[ーッ]*){2,}|(?:な[ーっ]*){2,}|(?:ナ[ーッ]*){2,}|(?:ル[ーッ]*){2,}`,
	`(?:[アあ][ァぁーッっ]*)+|(?:[オお][ォぉーッっ]*)+|(?:[ウう][ゥぅーッっ]*)+|(?:ウォ[ウオォーッ]*)+|(?:イェ[イーッ]*)+|イエー+イ?|ヘイ|ワオ|フー+|ふー+`,
	`라+|나{2,}|[오우워예어아]+|음+`,
	`(?:ла+)+|(?:на+){2,}|о+|а{2,}|у+|э+й+|хе+й+|оу+|е+е+`,
}, "|") + `)$`)
