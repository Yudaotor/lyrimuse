package main

import (
	"log"
	"slices"
	"strings"
	"unicode"
)

// 标题反查只凭时长改写曲名时的两道核对:
//   - titleSearchHanContradicts:歌手泛搜挑出的曲名和本地曲名都是汉字、一个字都不共享,是两首歌,不用这个改写;
//   - titleRewriteReference:原名已经搜到这首歌的机器转写(歌名、歌手、时长都对得上,只是没人印证才判了废)时,改写之后那一轮
//     搜来的词要跟它对得上才收。机器转写跟着这条录音走,词不一定全对,但认得出是不是同一首。
//
// 见 09 章决策 565。

// titleSearchHanContradicts:歌手泛搜只凭时长挑出来的曲名 found 跟本地曲名 title 是不是明摆着两首汉字歌名 —— 去掉括号段、统一繁简
// 之后两边都有汉字、没有假名和谚文,一个汉字、一个词都不共享。本地专辑名或歌手串里就有 found 时不算:换歌那一拍播放器还报着
// 上一首的曲名,专辑已经是这一首;有的条目把署名填进曲名、真正的曲名在歌手串里。
func titleSearchHanContradicts(artist, title, album, found string) bool {
	local, cand := foldHanLookalikes(stripParens(cleanMediaTag(title))), foldHanLookalikes(stripParens(found))
	if containsKana(local+cand) || containsHangul(local+cand) {
		return false
	}
	nl, nc := normLoose(local), normLoose(cand)
	if !containsHan(nl) || !containsHan(nc) ||
		strings.ContainsFunc(nl, func(r rune) bool { return unicode.Is(unicode.Han, r) && strings.ContainsRune(nc, r) }) {
		return false
	}
	if strings.Contains(normLoose(album), nc) || strings.Contains(normLoose(artist), nc) {
		return false
	}
	words := titleSearchWords(cand)
	return !slices.ContainsFunc(titleSearchWords(local), func(w string) bool { return slices.Contains(words, w) })
}

// titleRewriteReference:原名搜到的机器转写的正文(3-gram,口径同跨源共识)。空的表示没有参照,改写那一轮照常采用。
type titleRewriteReference []map[string]struct{}

// newTitleRewriteReference:method 是只凭时长改写曲名的那两路(歌手泛搜、同专辑曲目表)时,从 results 里收歌名、歌手过闸,时长对得上,
// 判废原因只是没人印证的机器转写。别的改写来路有自己的证据(原产地商店按专辑或 ISRC、按歌词搜拿词核对过),不设参照。
func newTitleRewriteReference(method, artist, title string, durationSecs float64, results []scoredLyricCandidateResult) titleRewriteReference {
	if method != lyricQueryReasonTitleSearch && method != lyricQueryReasonTitleAlbum {
		return nil
	}
	var ref titleRewriteReference
	for _, r := range results {
		if !lyricRejectedAsMachine(r) || !sourceDurationFits(durationSecs, r.SourceReportedDurationSecs) ||
			!lyricTitleAccepted(r.Title, title) || !lyricSourceArtistMatches(r.Artist, artist) {
			continue
		}
		if g := isrcRetryGrams(r.Lyrics); g != nil {
			ref = append(ref, g)
		}
	}
	return ref
}

// filter:有参照时只留跟其中一份对得上(lyricConsensusSimThreshold)的候选,顺序不变。纯音乐、有歌没词的标记和正文太短的说不清是
// 哪一首,也不留。
func (ref titleRewriteReference) filter(extra []scoredLyricCandidateResult) []scoredLyricCandidateResult {
	if len(ref) == 0 {
		return extra
	}
	var kept []scoredLyricCandidateResult
	for _, r := range extra {
		g := isrcRetryGrams(r.Lyrics)
		if g != nil && slices.ContainsFunc(ref, func(x map[string]struct{}) bool { return gramJaccard(g, x) >= lyricConsensusSimThreshold }) {
			kept = append(kept, r)
		}
	}
	return kept
}

// wrap:中途推给界面的结果同样先筛;一条都没留下时连封面、链接也不给。
func (ref titleRewriteReference) wrap(update lyricSearchUpdateFunc) lyricSearchUpdateFunc {
	if update == nil || len(ref) == 0 {
		return update
	}
	return func(vne neteaseInfo, vres []scoredLyricCandidateResult, done, total int) {
		kept := ref.filter(vres)
		if len(kept) == 0 {
			vne = neteaseInfo{}
		}
		update(vne, kept, done, total)
	}
}

// adopt:改写那一轮的最终结果筛一遍,有挡下的写日志。一条都没留下时返回空的 neteaseInfo:那一轮的封面、链接是另一首歌的。
func (ref titleRewriteReference) adopt(method, artist, title, corrected string, ne neteaseInfo, extra []scoredLyricCandidateResult) (neteaseInfo, []scoredLyricCandidateResult) {
	kept := ref.filter(extra)
	if len(kept) < len(extra) {
		log.Printf("lyrics: %s rewrote %q to %q for %q by duration only: dropped %d of %d candidates that do not match the machine transcript found under the original title",
			method, title, corrected, artist, len(extra)-len(kept), len(extra))
	}
	if len(ref) > 0 && len(kept) == 0 {
		return neteaseInfo{}, nil
	}
	return ne, kept
}
