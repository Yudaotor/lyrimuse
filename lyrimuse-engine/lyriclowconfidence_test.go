package main

import (
	"fmt"
	"testing"
)

func TestApplyLowConfidenceYield(t *testing.T) {
	low := func(score int, edit func(*scoredLyricCandidateResult)) scoredLyricCandidateResult {
		c := scoredLyricCandidateResult{Source: "unison", Score: score, Lyrics: unisonTestLRC, HasWordTiming: true, lowConfidence: true}
		if edit != nil {
			edit(&c)
		}
		return c
	}
	other := func(score int, edit func(*scoredLyricCandidateResult)) scoredLyricCandidateResult {
		c := scoredLyricCandidateResult{Source: "lrclib", Score: score, Lyrics: unisonTestLRC}
		if edit != nil {
			edit(&c)
		}
		return c
	}
	word := func(c *scoredLyricCandidateResult) { c.HasWordTiming = true }
	peers := func(c *scoredLyricCandidateResult) { c.ConsensusPeers = []string{"lrclib"} }
	for name, tc := range map[string]struct {
		in   []scoredLyricCandidateResult
		want int
	}{
		"别家没有能用的":     {[]scoredLyricCandidateResult{low(900, nil)}, 900},
		"别家只有纯文本":     {[]scoredLyricCandidateResult{low(900, nil), other(500, func(c *scoredLyricCandidateResult) { c.PlainTextOnly = true })}, 900},
		"别家被判不能用":     {[]scoredLyricCandidateResult{low(900, nil), other(-1, nil)}, 900},
		"别家有逐字":       {[]scoredLyricCandidateResult{low(900, peers), other(700, word)}, 699},
		"没人互证":        {[]scoredLyricCandidateResult{low(900, nil), other(700, nil)}, 699},
		"别家只有逐行、有人互证": {[]scoredLyricCandidateResult{low(900, peers), other(700, nil)}, 900},
		"本来就低":        {[]scoredLyricCandidateResult{low(300, nil), other(700, word)}, 300},
		"同分也让":        {[]scoredLyricCandidateResult{low(700, nil), other(700, word)}, 699},
		"别家零分":        {[]scoredLyricCandidateResult{low(500, nil), other(0, nil)}, 0},
		"没标低的不动": {[]scoredLyricCandidateResult{low(900, func(c *scoredLyricCandidateResult) { c.lowConfidence = false }),
			other(700, word)}, 900},
		"同样标了低的不互相压": {[]scoredLyricCandidateResult{low(900, nil), low(800, nil)}, 900},
		"别家只配当纯文本": {[]scoredLyricCandidateResult{low(900, nil), other(lyricScoreFloor, func(c *scoredLyricCandidateResult) {
			c.ScoreTerms = []scoreTerm{{Kind: scoreTermDurationOvershoot, Points: -700}}
		})}, 900},
	} {
		before := tc.in[0].Score
		applyLowConfidenceYield(tc.in)
		got := tc.in[0]
		if got.Score != tc.want {
			t.Errorf("%s: %d,要 %d", name, got.Score, tc.want)
		}
		if changed := len(got.ScoreTerms) == 1 && got.ScoreTerms[0].Kind == scoreTermLowConfidence && before+got.ScoreTerms[0].Points == got.Score; changed != (before != tc.want) {
			t.Errorf("%s: 明细 %+v", name, got.ScoreTerms)
		}
	}
}

// 「顺序优先」不比分:该让位的那条分数本来就低、没有扣分项时也跳过,别家没有能用的时照常当选。
func TestLowConfidenceYieldsInPriorityOrder(t *testing.T) {
	low := scoredLyricCandidateResult{Source: "unison", Score: 300, Lyrics: unisonTestLRC, lowConfidence: true}
	other := scoredLyricCandidateResult{Source: "lrclib", Score: 700, Lyrics: unisonTestLRC, HasWordTiming: true}
	peers := low
	peers.ConsensusPeers = []string{"lrclib"}
	line := other
	line.HasWordTiming = false
	for name, tc := range map[string]struct {
		in   []scoredLyricCandidateResult
		want bool
	}{
		"别家有逐字":       {[]scoredLyricCandidateResult{low, other}, false},
		"别家只有逐行、有人互证": {[]scoredLyricCandidateResult{peers, line}, true},
		"别家没有能用的":     {[]scoredLyricCandidateResult{low}, true},
	} {
		applyLowConfidenceYield(tc.in)
		if got := priorityCandidateClean(tc.in[0]); got != tc.want {
			t.Errorf("%s: %v", name, got)
		}
		if tc.in[0].Score != 300 || len(tc.in[0].ScoreTerms) != 0 {
			t.Errorf("%s: 分数和明细不该动 %+v", name, tc.in[0])
		}
	}
}

// 几轮合并时候选带着上一轮的标记进来:这一批里没有别家能用的,就不该再让。
func TestLowConfidenceYieldIsRecomputedPerBatch(t *testing.T) {
	low := scoredLyricCandidateResult{Source: "unison", Score: 300, Lyrics: unisonTestLRC, lowConfidence: true, lowConfidenceYields: true}
	bad := scoredLyricCandidateResult{Source: "lrclib", Score: -1, Lyrics: unisonTestLRC}
	batch := []scoredLyricCandidateResult{low, bad}
	applyLowConfidenceYield(batch)
	if batch[0].lowConfidenceYields || !priorityCandidateClean(batch[0]) {
		t.Error("沿用了上一轮的让位标记")
	}
}

// 两条流水线(单轮排序、几轮合并)都要让位。
func TestLowConfidenceYieldsInBothPipelines(t *testing.T) {
	word := func(shift int) string {
		return fmt.Sprintf("[%d,900](%d,400,0)First (%d,500,0)line\n[%d,900](%d,400,0)Second (%d,500,0)line\n[%d,900](%d,400,0)Third (%d,500,0)line",
			1000+shift, 1000+shift, 1400+shift, 4000+shift, 4000+shift, 4400+shift, 7000+shift, 7000+shift, 7400+shift)
	}
	result := func(low bool) lyricSourceResult {
		return lyricSourceResult{lyr: "[00:01.00]First line\n[00:04.00]Second line\n[00:07.00]Third line", yrc: word(0),
			matchTitle: unisonTestTitle, matchArtist: unisonTestArtist, matchAlbum: unisonTestAlbum, lowConfidence: low}
	}
	for _, low := range []bool{true, false} {
		ranked := rankLyricSourceResults(unisonTestArtist, unisonTestTitle, unisonTestAlbum, 200,
			map[string]lyricSourceResult{lyricSourceUnison: result(low), lyricSourceLRCLIB: {lyr: unisonTestLRC, matchTitle: unisonTestTitle, matchArtist: unisonTestArtist}})
		for name, got := range map[string][]scoredLyricCandidateResult{"单轮": ranked,
			"合并": mergeLyricCandidateRounds(unisonTestArtist, unisonTestTitle, unisonTestAlbum, 200, ranked, nil)} {
			if len(got) != 2 || got[1].Score < 0 {
				t.Fatalf("%s 低=%v:前提两条都能用 %+v", name, low, got)
			}
			if (got[0].Source == lyricSourceLRCLIB) != low {
				t.Errorf("%s 低=%v:冠军 %s(%d 比 %d)", name, low, got[0].Source, got[0].Score, got[1].Score)
			}
		}
	}
}
