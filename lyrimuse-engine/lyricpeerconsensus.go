package main

// applyPeerConsensusRequirement:描述符带 RequiresPeerConsensus 的源,候选没有别家正文互证(ConsensusPeers 为空)时判废:分数 -1、
// 记 scoreRejectNoPeerConsensus。别家都没有词、只有它一家时同样判废。别的源的候选不动。两条流水线(rankLyricSourceResultsWith、
// mergeLyricCandidateRounds)都要调,在共识名单算好之后、各道扣分之前。见 09 章决策 487。
func applyPeerConsensusRequirement(reg *lyricProviderRegistry, results []scoredLyricCandidateResult) {
	for i := range results {
		r := &results[i]
		if r.Score < 0 || r.Lyrics == "" || len(r.ConsensusPeers) > 0 || !reg.sourceRequiresPeerConsensus(r.Source) {
			continue
		}
		r.Score, r.ScoreTerms = -1, []scoreTerm{{Kind: scoreRejectNoPeerConsensus}}
	}
}
