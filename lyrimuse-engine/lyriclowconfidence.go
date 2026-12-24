package main

// applyLowConfidenceYield:源自己标了可信度低的候选(lowConfidence,只有 unison 会标)让到别家后面。这一轮别家有能用的候选时:
//   - 别家有带逐字的,或者它的正文没有别家互证(ConsensusPeers 为空):标上 lowConfidenceYields,分数不低于别家最高分的压到
//     它减一、记 scoreTermLowConfidence。
//   - 别家都只有逐行、它的正文又有人互证:照常比分,它带逐字时多半胜出。
//
// 别家一份能用的都没有时不动:有总比没有强。只配当纯文本的(lyricsLowConfidence)不算能用。同样标了低的几条之间不互相压。两条流水线(rankLyricSourceResultsWith、
// mergeLyricCandidateRounds)都要调,在各道加扣分之后、排序之前。每次按这一批重新标:几轮合并时上一轮标过的不沿用。取值依据见 09 章决策 539。
func applyLowConfidenceYield(results []scoredLyricCandidateResult) {
	best, wordTimed := -1, false
	for i := range results {
		r := &results[i]
		r.lowConfidenceYields = false
		if r.lowConfidence || r.Score < 0 || r.Lyrics == "" || r.PlainTextOnly || r.lyricsLowConfidence() {
			continue
		}
		best = max(best, r.Score)
		wordTimed = wordTimed || r.HasWordTiming
	}
	if best < 0 {
		return
	}
	for i := range results {
		r := &results[i]
		if !r.lowConfidence || r.Lyrics == "" || (!wordTimed && len(r.ConsensusPeers) > 0) {
			continue
		}
		r.lowConfidenceYields = true
		if r.Score < best {
			continue
		}
		capped := max(best-1, 0)
		r.ScoreTerms = append(r.ScoreTerms, scoreTerm{Kind: scoreTermLowConfidence, Points: capped - r.Score})
		r.Score = capped
	}
}
