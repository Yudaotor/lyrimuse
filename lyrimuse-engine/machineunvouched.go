package main

import (
	"context"
	"log"
	"slices"
	"strings"
)

// 没有任何印证也放行的机器转写:一份能用的词都没有、别的源也没给出纯文本时,歌名、歌手、时长都跟本地这首一致的机器转写拿来兜底。
// 分数压到 lyricScoreFloor(scoreTermMachineUnvouched):别的源以后给出能用的词,分数一定比它高,补空、升级重试照常换掉它。
//
// 机器转写在没有人声的录音上是胡写的,所以要先确认没有源说它没有人声:调用方 witnessMachineTranscripts 已经看过这一轮没有纯音乐、没有
// 人声、有歌没词的说法,开着的那几家都答了;这里还要求内置的那几家一家都没关、没被这一轮限定在外(unvouchedDeniersAsked)——
// 常常只有一家说得出来。QQ、酷狗、酷我的转写是同一份的副本,几家一致不算印证。见 09 章决策 566。

// unvouchedMinBodyRunes:正文(lyricConsensusBody)至少这么多字才放行。没有人声的录音上只转写出零星几句。
const unvouchedMinBodyRunes = 100

// unvouchedMaxDurationGapSecs:源自报时长和本地时长最多差这么多秒。
const unvouchedMaxDurationGapSecs = 2.0

// instrumentalHintWords:曲名、专辑名里带着就多半是乐器演奏的词(归一后按子串比)。只用来挡没有印证的机器转写,挡错了照旧是没有词。
var instrumentalHintWords = []string{
	"钢琴", "吉他", "独奏", "协奏", "重奏", "合奏", "演奏", "萨克斯", "小提琴", "大提琴", "二胡", "古筝", "琵琶", "长笛", "口琴", "陶笛", "葫芦丝",
	"轻音乐", "背景音乐", "配乐", "氛围音乐", "器乐", "交响", "八音盒", "音乐盒", "白噪音", "铃声",
	"piano", "guitar", "saxophone", "violin", "cello", "orchestra", "symphony", "instrumental", "karaoke", "backingtrack",
	"musicbox", "lullaby", "soundtrack", "score", "jazz", "bgm", "lofi",
}

// releaseUnvouchedTranscripts:给 results 里够条件的机器转写标上 machineUnvouched,标了任何一条就返回 true,调用方要重新打分。
func releaseUnvouchedTranscripts(ctx context.Context, artist, title, album string, durationSecs float64, results []scoredLyricCandidateResult) bool {
	if len(plainTextCandidates(results)) > 0 || !unvouchedDeniersAsked(ctx) || instrumentalHinted(title, album) {
		return false
	}
	released := false
	for i := range results {
		r := &results[i]
		if !lyricRejectedAsMachine(*r) || !unvouchedTranscriptIsThisSong(artist, title, durationSecs, *r) {
			continue
		}
		r.machineUnvouched = true
		released = true
		log.Printf("lyrics: machine transcript from %s for %q - %q has no human lyrics to check against, using it as the last resort", r.Source, artist, title)
	}
	return released
}

// unvouchedTranscriptIsThisSong:机器转写 r 就是本地这一首 —— 歌名归一后全等、歌手过严格闸、时长差不过 unvouchedMaxDurationGapSecs,
// 源那边登记的歌名和专辑没说是伴奏或乐器演奏,正文够长。
func unvouchedTranscriptIsThisSong(artist, title string, durationSecs float64, r scoredLyricCandidateResult) bool {
	name := normLoose(title)
	gap := r.SourceReportedDurationSecs - durationSecs
	return name != "" && normLoose(r.Title) == name && artistMatches(r.Artist, artist) &&
		durationSecs > 0 && r.SourceReportedDurationSecs > 0 && max(gap, -gap) <= unvouchedMaxDurationGapSecs &&
		!localIsInstrumentalVersion(r.Title, r.Album) && !instrumentalHinted(r.Title, r.Album) &&
		len([]rune(lyricConsensusBody(r.Lyrics))) >= unvouchedMinBodyRunes
}

func instrumentalHinted(title, album string) bool {
	text := normLoose(title) + "|" + normLoose(album)
	return slices.ContainsFunc(instrumentalHintWords, func(w string) bool { return strings.Contains(text, w) })
}

// unvouchedDeniersAsked:内置的联网源里,会说「纯音乐」「没有歌词」的那几家(只当兜底的 instrumentalFallbackNoVocals 不算)都开着、这一轮
// 都问了。答没答由 machineDeniersAnswered 看。
func unvouchedDeniersAsked(ctx context.Context) bool {
	reg, only := lyricProviders(), lyricSourceOnlyFrom(ctx)
	return !slices.ContainsFunc(networkLyricSourceNames(), func(s string) bool {
		d := reg.descriptor(s)
		if d == nil || d.Origin == originDynamic || d.Assembly == nil || d.Assembly.Instrumental&^instrumentalFallbackNoVocals == 0 {
			return false
		}
		return !lyricSourceEnabled(s) || only != nil && !only[s]
	})
}

// unvouchedTranscriptShown:条目现在这份歌词是没有任何印证的机器转写:自动选的、只得了底分、正文带着机器生成的标记。
func unvouchedTranscriptShown(e enrichEntry) bool {
	return !e.lyricsFromUser() && !e.Lyrics.IsZero() && e.LyricsScore <= lyricScoreFloor &&
		(lyricMachineGenerated(e.Lyrics.String()) || lyricMachineGenerated(e.LyricsYRC.String()))
}
