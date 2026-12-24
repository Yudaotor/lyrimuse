package main

import (
	"log"
	"os"
	"slices"
	"strings"
)

// 低可信、另一段录音的歌词只给纯文本:候选打完分只剩夹底的 1 分(scoreLyricCandidateDetailed 末尾「负分夹到 1」),扣分里
// 又有说明它是给另一段录音做的那几类(otherRecordingTerms)—— 词多半是这首歌的,时间轴是别的剪辑、别的版本的。这种候选
// 不当冠军滚动显示(lyricCandidateUsable 不算它能用),没有别的能用的候选时,它的正文去掉时间戳当纯文本兜底收下
// (autoPlainTextFallback):歌词窗口看得到全文,悬浮歌词、灵动岛、菜单栏不滚动。只吃了 durationOff(尾奏长、只转写了半首)
// 的 1 分候选照常当冠军。存量由 demoteLowConfidenceLyrics 改成纯文本。见 09 章决策 443。

// lyricScoreFloor:打完分夹到的底分。
const lyricScoreFloor = 1

// otherRecordingTerms:说明这份词是给另一段录音做的扣分项:末句超过曲长、源自报时长对不上、版本限定词对不上。
var otherRecordingTerms = []string{scoreTermDurationOvershoot, scoreTermSourceDurationOff, scoreTermVersionTags}

// lowConfidenceOtherRecording:分数在底分上、扣分里有 otherRecordingTerms 的一项。打分候选和判决留痕里的候选共用。
func lowConfidenceOtherRecording(score int, terms []scoreTerm) bool {
	if score > lyricScoreFloor {
		return false
	}
	return slices.ContainsFunc(terms, func(t scoreTerm) bool {
		return t.Points < 0 && slices.Contains(otherRecordingTerms, t.Kind)
	})
}

// lyricsLowConfidence:这条候选只配当纯文本(lowConfidenceOtherRecording)。分数为负的本来就不能用,不算。
func (c scoredLyricCandidateResult) lyricsLowConfidence() bool {
	return c.Score >= 0 && !c.PlainTextOnly && lowConfidenceOtherRecording(c.Score, c.ScoreTerms)
}

// lowConfidencePlainText:pickLyricCandidatePreferring 没挑出冠军时,按同样的规矩、把低可信的也算上本该赢的那一条;它是
// 低可信的,返回它去掉时间戳的正文(untimedLyricsText,不到 3 行正文时为空)和来源。
func lowConfidencePlainText(scored []scoredLyricCandidateResult, sourceChoice string) (lyrics, source string) {
	if sourceChoice != "" {
		scored = slices.DeleteFunc(slices.Clone(scored), func(c scoredLyricCandidateResult) bool { return c.Source != sourceChoice })
	}
	c := pickLyricCandidateWith(scored, lyricCandidateUsableWith(scored, true))
	if c == nil || !c.lyricsLowConfidence() {
		return "", ""
	}
	if text := untimedLyricsText(c.Lyrics); text != "" {
		return text, c.Source
	}
	return "", ""
}

// autoPlainTextFallback:没有能当冠军的候选时自动收下的纯文本。先是被低可信拦下的那条(lowConfidencePlainText),它是另一段
// 录音的词,这一轮有本录音自己的纯文本(ownRecordingPlainText)时用本录音的;没有被拦下的再按 plainTextFallbackFor 挑只有
// 纯文本的候选。首次解析、升级重试 / 补空两个写入点共用,调用方的前提同 plainTextFallbackFor。
func autoPlainTextFallback(scored []scoredLyricCandidateResult, sourceChoice string, q plainTextQuery) (lyrics, source string) {
	if lyrics, source = lowConfidencePlainText(scored, sourceChoice); lyrics != "" {
		if own, ownSource := ownRecordingPlainText(scored, sourceChoice, q); own != "" {
			return own, ownSource
		}
		return lyrics, source
	}
	return plainTextFallbackFor(scored, q)
}

const (
	migrationLowConfidenceLyrics        = "low_confidence_other_recording_lyrics"
	migrationLowConfidenceLyricsVersion = 1
)

// lowConfidenceDemoteCandidate:存量修复要看判决的条目 —— 动得了(lyricsResetEligible),分数在底分上。
func lowConfidenceDemoteCandidate(e enrichEntry, pinned bool) bool {
	return lyricsResetEligible(e, pinned) && e.LyricsScore <= lyricScoreFloor
}

// lyricsWinnerLowConfidence:产生现在这份歌词的那一轮判决(要带明细)里,冠军就是现在的来源、冠军那条低可信。找不到冠军那一条
// 的不算。
func lyricsWinnerLowConfidence(e enrichEntry, d *lyricsDecision) bool {
	if d == nil || d.Winner == "" || d.Winner != e.LyricsSource {
		return false
	}
	for _, c := range d.Candidates {
		if c.Source == d.Winner && !c.Instrumental && !c.TrackFoundNoLyrics {
			return lowConfidenceOtherRecording(c.Score, c.ScoreTerms)
		}
	}
	return false
}

// demoteLowConfidenceLyrics:启动迁移。现在这份歌词是低可信冠军(lyricsWinnerLowConfidence)的条目,歌词那一族清成没解析过
// (resetRemovedSourceLyrics),这份正文去掉时间戳留作纯文本兜底(条目原来有纯文本的留原来那份),导出的歌词文件和判决旁路
// 文件删掉;之后补空照常重搜,有了能用的带时间戳的词就换上。锁定、选过、校准过、选定来源、标了纯音乐的不动。位置紧跟
// resetCreditOnlyLyrics(排在 importLyricsFromFiles 之后、exportLyricsFiles 之前)。挂水位、只跑一次。
func demoteLowConfidenceLyrics() {
	scope := migrationScopeOf(migrationLowConfidenceLyrics, migrationLowConfidenceLyricsVersion).wholeLibraryOnly()
	if scope.skip() {
		return
	}
	pins := lyricsPinnedKeys() // 读文件,不能压在 enrichMu 里(见 lyricsPinnedKeys 头注)
	var list []lyricsResetPending
	enrichMu.Lock()
	for k, e := range scope.entries() {
		if lowConfidenceDemoteCandidate(e, pins[k]) {
			list = append(list, lyricsResetPending{k, e})
		}
	}
	enrichMu.Unlock()
	var hit []string
	for _, p := range list {
		if lyricsWinnerLowConfidence(p.e, withDecisionDetails(p.key, lyricsDecisionForCurrent(p.e))) {
			hit = append(hit, p.key)
		}
	}
	var demoted []string
	plain := 0
	enrichMu.Lock()
	for _, k := range hit {
		e, ok := enrichCache[k]
		if !ok || !lowConfidenceDemoteCandidate(e, pins[k]) {
			continue
		}
		cancelInFlightEnrichLocked(k)
		text, source, credit := untimedLyricsText(e.Lyrics.String()), e.LyricsSource, e.LyricsCredit
		keptPlain, keptSource, keptCredit := e.PlainLyrics, e.PlainLyricsSource, e.PlainLyricsCredit
		resetRemovedSourceLyrics(&e)
		switch {
		case !keptPlain.IsZero():
			e.setPlainLyrics(keptPlain, keptSource, keptCredit)
		case text != "":
			e.setPlainLyrics(bt(text), source, credit)
		}
		if !e.PlainLyrics.IsZero() {
			plain++
		}
		enrichCache[k] = e
		demoted = append(demoted, k)
	}
	if len(demoted) > 0 {
		enrichDirty = true
	}
	enrichMu.Unlock()
	slices.Sort(demoted)
	if len(demoted) > 0 {
		saveEnrichCache()
	}
	files := 0
	for _, k := range demoted {
		for _, p := range lyricsFilesOwnedBy(k) {
			if os.Remove(p) == nil {
				files++
			}
		}
		removeDecisionSidecar(k)
		removeEmptiedLyricsBody(k)
	}
	log.Printf("low-confidence lyrics: checked %d entries scored %d, demoted %d lyrics of another recording (%d kept as plain text), removed %d lyrics files: %s",
		len(list), lyricScoreFloor, len(demoted), plain, files, strings.Join(demoted, "; "))
	scope.markDone(migrationLowConfidenceLyrics, migrationLowConfidenceLyricsVersion)
}
