package main

// applyPeerNoLyricsYield:描述符带 YieldsToPeerNoLyrics 的源,候选没有别家正文互证(ConsensusPeers 为空),而这一轮别家明说
// 这首是纯音乐(Instrumental 标记,含播放器说的)或曲库里有这首、没有歌词(TrackFoundNoLyrics 标记)时判废:分数 -1、记
// scoreRejectPeersSayNoLyrics。汽水「没有人声」的兜底(NoVocalsFallback)不算明说(09 章决策 423)。别的源的候选不动。
// 两条流水线(rankLyricSourceResultsWith、mergeLyricCandidateRounds)都要调,在标记都并进来之后、各道扣分之前。见 09 章决策 481。
func applyPeerNoLyricsYield(reg *lyricProviderRegistry, results []scoredLyricCandidateResult) {
	for i := range results {
		r := &results[i]
		if r.Score < 0 || r.Lyrics == "" || len(r.ConsensusPeers) > 0 || !reg.sourceYieldsToPeerNoLyrics(r.Source) {
			continue
		}
		if peerSaysNoLyrics(results, r.Source) {
			r.Score, r.ScoreTerms = -1, []scoreTerm{{Kind: scoreRejectPeersSayNoLyrics}}
		}
	}
}

// peerSaysNoLyrics:results 里有 source 以外的源明说这首是纯音乐或没有歌词。
func peerSaysNoLyrics(results []scoredLyricCandidateResult, source string) bool {
	for _, m := range results {
		if m.Source != source && (m.Instrumental || m.TrackFoundNoLyrics) && !m.NoVocalsFallback {
			return true
		}
	}
	return false
}
