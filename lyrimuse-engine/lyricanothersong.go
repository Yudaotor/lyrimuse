package main

import (
	"slices"
	"sort"
)

// 冠军的歌名跟本地对不上、另有歌名满档的候选又不是同一首歌时,让位。判据与回放见 09 章决策 561。
//
// 歌名对不上的候选只会从标题反查改写曲名之后的几轮、或只凭专辑和时长挑的后备闸进来,多数是同一首歌的译名、原名;错的那几首
// 凭时长挑中了同一歌手的另一首,自己带逐字、几家副本又一样,比分兜不住。markAnotherSongLyrics 把这种候选标成 anotherSong、
// 分数压到底分:它不当冠军,也不当纯文本兜底(lyricCandidateUsableWith)。要同时满足:
//   - 歌名 0 分(连正文互证伙伴的都没继承到),源报了歌名,身份不是播放器本地数据给的;
//   - 有「歌名满档」的候选(titleBackedRival):算一整家的来源,自报曲长跟本地差不超过 timelineAnchorDurationToleranceSecs、
//     没有扣分,只有纯文本的也算;
//   - 这样的候选里至少一份说得准不是同一首歌、没有一份是同一首歌(sameSongVerdict)。

// sameSong 是两份候选是不是同一首歌的结论。
type sameSong int

const (
	sameSongUnknown sameSong = iota
	sameSongYes
	sameSongNo
)

const (
	// onsetAlignedShare:每句起点对得上的比例到这个数算同一段录音。同一录音不同源 94% 到得了,时长相近的不同歌 1.9%。
	onsetAlignedShare = 0.6
	onsetToleranceMs  = 400
	// onsetMaxShiftMs、onsetShiftStepMs:两份整体错开多少以内都试一遍,取对得最多的。
	onsetMaxShiftMs  = 1500
	onsetShiftStepMs = 250
	onsetMinLines    = 8
	// anotherSongMaxTextSim:只有纯文本可比时,两份正文 3-gram 相似度不超过它才算互证为零。
	anotherSongMaxTextSim = 0.02
)

// currentIsAnotherSong:current 跟这一轮标了 anotherSong 的某份候选是同一份词。
func currentIsAnotherSong(current string, scored []scoredLyricCandidateResult) bool {
	body := ""
	return slices.ContainsFunc(scored, func(c scoredLyricCandidateResult) bool {
		if !c.anotherSong {
			return false
		}
		if body == "" {
			body = lyricConsensusBody(current)
		}
		return lyricBodySimilarity(body, lyricConsensusBody(c.Lyrics)) >= lyricConsensusSimThreshold
	})
}

// titleBackedRival:c 能不能拿来否决歌名对不上的候选。只有纯文本的候选打分在第一步就判了 -1,歌名单独算。
func titleBackedRival(reg *lyricProviderRegistry, q plainTextQuery, c scoredLyricCandidateResult) bool {
	if !reg.wholeSource(c.Source) || c.Instrumental || c.TrackFoundNoLyrics || c.Lyrics == "" ||
		!withinAnchorDuration(c.SourceReportedDurationSecs, q.durationSecs) || titleMatchTierPoints(c.Title, q.title) < titleMatchFullPoints {
		return false
	}
	if c.PlainTextOnly {
		return !plainTextWithoutLyrics(c.Lyrics, c.Title) && !q.ofOtherRecording(c)
	}
	if c.Score < lyricScoreFloor {
		return false
	}
	for _, t := range c.ScoreTerms {
		if t.Points < 0 {
			return false
		}
	}
	return true
}

// sameSongVerdict:歌名对不上的 c 跟歌名满档的 rival 是不是同一首歌。正文互证的是;都带时间轴时看每句起点(拼音、罗马字、译文版
// 正文对不上、起点对得上)。rival 只有纯文本时没有起点可比,只在两份的主要文字不同、正文没有一点相同时说不是;rival 是拉丁
// 字母、c 不是的说不准:那可能是同一首歌的罗马字版。
func sameSongVerdict(c, rival scoredLyricCandidateResult) sameSong {
	a, b := lyricConsensusBody(c.Lyrics), lyricConsensusBody(rival.Lyrics)
	if min(len([]rune(a)), len([]rune(b))) < lyricConsensusMinBodyRunes {
		return sameSongUnknown
	}
	sim := lyricBodySimilarity(a, b)
	if sim >= lyricConsensusSimThreshold {
		return sameSongYes
	}
	if rival.PlainTextOnly {
		sa, sb := dominantScript(a), dominantScript(b)
		if sa != sb && sb != scriptLatin && sim <= anotherSongMaxTextSim {
			return sameSongNo
		}
		return sameSongUnknown
	}
	share, ok := onsetShare(displayedTimeline(c.Lyrics, c.LyricsYRC), displayedTimeline(rival.Lyrics, rival.LyricsYRC))
	switch {
	case !ok:
		return sameSongUnknown
	case share >= onsetAlignedShare:
		return sameSongYes
	}
	return sameSongNo
}

// onsetShare:行数少的那份有多少句的起点在另一份里也有(差 onsetToleranceMs 以内),整体错开 onsetMaxShiftMs 以内取对得最多的。
// 哪一份不到 onsetMinLines 行就不比。
func onsetShare(a, b []timelineLine) (float64, bool) {
	if len(a) > len(b) {
		a, b = b, a
	}
	if len(a) < onsetMinLines {
		return 0, false
	}
	best := 0
	for shift := -onsetMaxShiftMs; shift <= onsetMaxShiftMs; shift += onsetShiftStepMs {
		n := 0
		for _, l := range a {
			at := l.ms + shift
			i := sort.Search(len(b), func(i int) bool { return b[i].ms >= at-onsetToleranceMs })
			if i < len(b) && b[i].ms <= at+onsetToleranceMs {
				n++
			}
		}
		best = max(best, n)
	}
	return float64(best) / float64(len(a)), true
}

// markAnotherSongLyrics 按文件头注的条件标 anotherSong。两条流水线(rankLyricSourceResultsWith、mergeLyricCandidateRounds)都要调,
// 在各道批级加扣分之后、applyWordTimingTitleOverride 之前:歌名满档的那份有没有扣分要等扣完才知道,标题否决要看让位之后谁领先。
// 每次按这一批重新标。
func markAnotherSongLyrics(reg *lyricProviderRegistry, results []scoredLyricCandidateResult, q plainTextQuery) {
	var rivals []int
	for i := range results {
		results[i].anotherSong = false
		if q.durationSecs > 0 && titleBackedRival(reg, q, results[i]) {
			rivals = append(rivals, i)
		}
	}
	if len(rivals) == 0 {
		return
	}
	var marked []int
	for i := range results {
		c := &results[i]
		if c.Score < 0 || c.Lyrics == "" || c.Title == "" || c.IdentityFromLocalClient || scoreTermPoints(c.ScoreTerms, scoreTermTitleMatch) != 0 {
			continue
		}
		no, yes := false, false
		for _, r := range rivals {
			switch sameSongVerdict(*c, results[r]) {
			case sameSongYes:
				yes = true
			case sameSongNo:
				no = true
			}
		}
		if !no || yes {
			continue
		}
		c.anotherSong = true
		marked = append(marked, i)
		if c.Score > lyricScoreFloor {
			c.ScoreTerms = append(c.ScoreTerms, scoreTerm{Kind: scoreTermTitleMatch, Points: lyricScoreFloor - c.Score})
			c.Score = lyricScoreFloor
		}
	}
	// 跟它们是同一份词、歌名同样对不上的纯文本也标上,别拿来当兜底。
	for i := range results {
		c := &results[i]
		if !c.PlainTextOnly || c.Lyrics == "" || titleMatchTierPoints(c.Title, q.title) > 0 {
			continue
		}
		c.anotherSong = slices.ContainsFunc(marked, func(m int) bool {
			return lyricBodySimilarity(lyricConsensusBody(c.Lyrics), lyricConsensusBody(results[m].Lyrics)) >= lyricConsensusSimThreshold
		})
	}
}
